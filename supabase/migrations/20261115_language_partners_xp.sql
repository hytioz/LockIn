-- Multiple focus partners, public session descriptions, one-time share XP, and activity feed fields.
-- Run after 20261114_unlimited_proof_gallery.sql on existing projects.

alter table public.shared_sessions
  add column if not exists tagged_friend_ids uuid[] not null default '{}'::uuid[],
  add column if not exists description text not null default '';
update public.shared_sessions
set tagged_friend_ids = array[tagged_friend_id]
where cardinality(tagged_friend_ids) = 0 and tagged_friend_id is not null;
alter table public.shared_sessions drop constraint if exists shared_sessions_description_length;
alter table public.shared_sessions add constraint shared_sessions_description_length
  check (char_length(description) <= 2000);

create table if not exists public.lockin_shared_session_rewards (
  user_id uuid not null references auth.users(id) on delete cascade,
  session_key text not null,
  xp integer not null default 25 check (xp = 25),
  created_at timestamptz not null default now(),
  primary key (user_id, session_key)
);
alter table public.lockin_shared_session_rewards enable row level security;
revoke all on public.lockin_shared_session_rewards from anon, authenticated;

create or replace function public.claim_lockin_share_xp(session_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  granted_xp integer;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  if not exists (select 1 from public.shared_sessions s where s.user_id = current_user_id and s.session_key = session_id) then
    raise exception 'Share the session before claiming its reward';
  end if;
  insert into public.lockin_shared_session_rewards (user_id, session_key)
  values (current_user_id, session_id)
  on conflict (user_id, session_key) do nothing
  returning xp into granted_xp;
  return coalesce(granted_xp, 0);
end;
$$;
revoke all on function public.claim_lockin_share_xp(text) from public;
revoke all on function public.claim_lockin_share_xp(text) from anon;
grant execute on function public.claim_lockin_share_xp(text) to authenticated;

drop function if exists public.share_lockin_session(text, uuid);
create function public.share_lockin_session(session_id text, tagged_friends uuid[] default '{}'::uuid[])
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  session_data jsonb;
  duration_seconds integer;
  start_time timestamptz;
  share_id uuid;
  partner_ids uuid[] := '{}'::uuid[];
  session_description text;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  select e.value into session_data
  from public.user_data d
  cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
    then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
  where d.user_id = current_user_id and e.value ->> 'id' = session_id
  limit 1;
  if session_data is null then raise exception 'Session not found'; end if;
  if coalesce(session_data ->> 'duration', '') !~ '^[0-9]{1,12}$' then raise exception 'Invalid session'; end if;
  duration_seconds := (session_data ->> 'duration')::integer;
  if duration_seconds < 30 or duration_seconds > 86400 then raise exception 'Invalid session duration'; end if;

  select coalesce(array_agg(distinct member_id order by member_id), '{}'::uuid[])
    into partner_ids from unnest(coalesce(tagged_friends, '{}'::uuid[])) as chosen(member_id)
    where member_id is not null;
  if exists (
    select 1 from unnest(partner_ids) as chosen(member_id)
    where chosen.member_id = current_user_id or not exists (
      select 1 from public.friendships f where f.status = 'accepted'
        and ((f.requester_id = current_user_id and f.addressee_id = chosen.member_id)
          or (f.requester_id = chosen.member_id and f.addressee_id = current_user_id))
    )
  ) then raise exception 'Choose accepted friends only'; end if;

  if coalesce(session_data ->> 'startedAt', '') ~ '^[0-9]{1,15}$' then
    start_time := to_timestamp(((session_data ->> 'startedAt')::numeric / 1000)::double precision);
  else
    start_time := now() - make_interval(secs => duration_seconds);
  end if;
  session_description := left(coalesce(nullif(session_data ->> 'notes', ''), nullif(session_data #>> '{journal,accomplished}', ''), ''), 2000);
  insert into public.shared_sessions (
    user_id, session_key, started_at, title, duration, category, rating,
    tagged_friend_id, tagged_friend_ids, description
  )
  values (
    current_user_id, session_id, start_time,
    left(coalesce(nullif(session_data ->> 'title', ''), 'Focus session'), 120), duration_seconds,
    left(coalesce(nullif(session_data ->> 'category', ''), 'Deep work'), 40),
    case when session_data ->> 'rating' ~ '^[1-5]$' then (session_data ->> 'rating')::integer else null end,
    partner_ids[1], partner_ids, session_description
  )
  on conflict (user_id, session_key) do update set
    started_at = excluded.started_at,
    title = excluded.title,
    duration = excluded.duration,
    category = excluded.category,
    rating = excluded.rating,
    tagged_friend_id = excluded.tagged_friend_id,
    tagged_friend_ids = excluded.tagged_friend_ids,
    description = excluded.description
  returning id into share_id;
  return share_id;
end;
$$;
revoke all on function public.share_lockin_session(text, uuid[]) from public;
revoke all on function public.share_lockin_session(text, uuid[]) from anon;
grant execute on function public.share_lockin_session(text, uuid[]) to authenticated;

drop function if exists public.get_lockin_social_feed();
create function public.get_lockin_social_feed()
returns table (
  id uuid, user_id uuid, display_name text, bio text, avatar_url text,
  level integer, frame_tier integer, title text, duration integer, category text,
  rating integer, started_at timestamptz, created_at timestamptz,
  tagged_friend_id uuid, tagged_friend text, session_key text,
  proof_type text, proof_summary text, proof_image_paths jsonb,
  description text, tagged_friend_ids uuid[]
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    s.title, s.duration, s.category, s.rating, s.started_at, s.created_at,
    s.tagged_friend_id,
    coalesce(partners.names, fp.display_name), s.session_key,
    s.proof_type, s.proof_summary, s.proof_image_paths,
    s.description, s.tagged_friend_ids
  from public.shared_sessions s
  join public.profiles p on p.id = s.user_id
  left join public.profiles fp on fp.id = s.tagged_friend_id
  left join lateral (
    select string_agg(distinct member.display_name, ', ' order by member.display_name) as names
    from unnest(coalesce(nullif(s.tagged_friend_ids, '{}'::uuid[]),
      case when s.tagged_friend_id is null then '{}'::uuid[] else array[s.tagged_friend_id] end)) as ids(member_id)
    join public.profiles member on member.id = ids.member_id
  ) partners on true
  where auth.uid() is not null
  order by s.created_at desc
  limit 50;
$$;
revoke all on function public.get_lockin_social_feed() from public;
revoke all on function public.get_lockin_social_feed() from anon;
grant execute on function public.get_lockin_social_feed() to authenticated;

create or replace function public.get_lockin_public_profile(target_id uuid)
returns table (
  user_id uuid, display_name text, bio text, goal text, avatar_url text,
  level integer, frame_tier integer, total_seconds bigint, total_sessions bigint,
  longest_session_seconds bigint, best_day_seconds bigint, joined_at timestamptz,
  shared_sessions jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  with session_rows as (
    select p.id,
      case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0 end as duration,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then e.value ->> 'date'
        when e.value ->> 'startedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((e.value ->> 'startedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
        when e.value ->> 'endedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((e.value ->> 'endedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
        else ''
      end as work_date
    from public.profiles p
    left join public.user_data d on d.user_id = p.id
    left join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
      then d.payload -> 'sessions' else '[]'::jsonb end) e(value) on true
    where p.id = target_id
  ), totals as (
    select id, coalesce(sum(duration), 0)::bigint as total_seconds,
      count(*) filter (where duration > 0)::bigint as total_sessions,
      coalesce(max(duration), 0)::bigint as longest_session_seconds
    from session_rows group by id
  ), days as (
    select id, work_date, sum(duration)::bigint as seconds
    from session_rows where work_date <> '' group by id, work_date
  )
  select p.id, p.display_name, p.bio, p.goal, p.avatar_url, p.level, p.frame_tier,
    coalesce(t.total_seconds, 0), coalesce(t.total_sessions, 0),
    coalesce(t.longest_session_seconds, 0), coalesce((select max(d.seconds) from days d where d.id = p.id), 0),
    u.created_at,
    coalesce((
      select jsonb_agg(to_jsonb(s) order by s.created_at desc)
      from (
        select sh.id, sh.session_key, sh.title, sh.description, sh.duration, sh.category, sh.rating, sh.started_at,
          sh.created_at, sh.proof_type, sh.proof_summary, sh.proof_image_paths, sh.tagged_friend_ids,
          coalesce(partners.names, fp.display_name) as tagged_friend
        from public.shared_sessions sh
        left join public.profiles fp on fp.id = sh.tagged_friend_id
        left join lateral (
          select string_agg(distinct member.display_name, ', ' order by member.display_name) as names
          from unnest(coalesce(nullif(sh.tagged_friend_ids, '{}'::uuid[]),
            case when sh.tagged_friend_id is null then '{}'::uuid[] else array[sh.tagged_friend_id] end)) as ids(member_id)
          join public.profiles member on member.id = ids.member_id
        ) partners on true
        where sh.user_id = p.id order by sh.created_at desc limit 10
      ) s
    ), '[]'::jsonb)
  from public.profiles p
  join auth.users u on u.id = p.id
  left join totals t on t.id = p.id
  where auth.uid() is not null and p.id = target_id;
$$;
revoke all on function public.get_lockin_public_profile(uuid) from public;
revoke all on function public.get_lockin_public_profile(uuid) from anon;
grant execute on function public.get_lockin_public_profile(uuid) to authenticated;


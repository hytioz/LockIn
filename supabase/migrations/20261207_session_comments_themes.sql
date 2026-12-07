-- Comments, square-avatar/profile metadata, pause summaries, and last-seen labels.

alter table public.profiles add column if not exists last_seen_at timestamptz;
update public.profiles set last_seen_at = coalesce(updated_at, now()) where last_seen_at is null;
alter table public.profiles alter column last_seen_at set default now();
alter table public.profiles alter column last_seen_at set not null;

alter table public.shared_sessions add column if not exists pauses integer not null default 0;
alter table public.shared_sessions add column if not exists pause_duration integer not null default 0;
alter table public.shared_sessions drop constraint if exists shared_sessions_pauses_nonnegative;
alter table public.shared_sessions add constraint shared_sessions_pauses_nonnegative check (pauses >= 0);
alter table public.shared_sessions drop constraint if exists shared_sessions_pause_duration_range;
alter table public.shared_sessions add constraint shared_sessions_pause_duration_range check (pause_duration >= 0);

update public.shared_sessions s
set pauses = case when e.value ->> 'pauses' ~ '^[0-9]{1,6}$' then (e.value ->> 'pauses')::integer else 0 end,
    pause_duration = case when e.value ->> 'pauseDuration' ~ '^[0-9]{1,10}$'
      then least(2147483647::numeric, (e.value ->> 'pauseDuration')::numeric)::integer else 0 end
from public.user_data d
cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
  then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
where d.user_id = s.user_id and e.value ->> 'id' = s.session_key;

create table if not exists public.shared_session_comments (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.shared_sessions(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists shared_session_comments_session_idx
  on public.shared_session_comments (session_id, created_at);
alter table public.shared_session_comments enable row level security;
revoke all on public.shared_session_comments from anon, authenticated;
grant select, insert, delete on public.shared_session_comments to authenticated;
drop policy if exists "Members read comments on shared sessions" on public.shared_session_comments;
create policy "Members read comments on shared sessions"
  on public.shared_session_comments for select to authenticated using (
    exists (select 1 from public.shared_sessions s where s.id = session_id)
  );
drop policy if exists "Members comment on shared sessions" on public.shared_session_comments;
create policy "Members comment on shared sessions"
  on public.shared_session_comments for insert to authenticated with check (
    (select auth.uid()) = user_id
    and exists (select 1 from public.shared_sessions s where s.id = session_id)
  );
drop policy if exists "Members remove own session comments" on public.shared_session_comments;
create policy "Members remove own session comments"
  on public.shared_session_comments for delete to authenticated using ((select auth.uid()) = user_id);

create or replace function public.get_lockin_session_comments(target_session_ids uuid[])
returns table (
  id uuid, session_id uuid, user_id uuid, display_name text, avatar_url text,
  level integer, frame_tier integer, body text, created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.session_id, c.user_id, p.display_name, p.avatar_url,
    p.level, p.frame_tier, c.body, c.created_at
  from public.shared_session_comments c
  join public.profiles p on p.id = c.user_id
  where auth.uid() is not null
    and c.session_id = any(coalesce(target_session_ids, '{}'::uuid[]))
    and exists (select 1 from public.shared_sessions s where s.id = c.session_id)
  order by c.created_at asc;
$$;
revoke all on function public.get_lockin_session_comments(uuid[]) from public, anon;
grant execute on function public.get_lockin_session_comments(uuid[]) to authenticated;

drop function if exists public.get_lockin_friends();
create function public.get_lockin_friends()
returns table (
  relationship_id uuid, member_id uuid, display_name text, bio text,
  avatar_url text, level integer, frame_tier integer, total_seconds bigint,
  status text, direction text, last_seen_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with relations as (
    select f.id, f.created_at,
      case when f.requester_id = auth.uid() then f.addressee_id else f.requester_id end as other_id,
      f.status,
      case when f.requester_id = auth.uid() then 'outgoing' else 'incoming' end as direction
    from public.friendships f
    where auth.uid() in (f.requester_id, f.addressee_id)
  ), totals as (
    select d.user_id,
      coalesce(sum(case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0 end), 0)::bigint as seconds
    from public.user_data d
    cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
      then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
    group by d.user_id
  )
  select r.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    coalesce(t.seconds, 0), r.status, r.direction,
    case when r.status = 'accepted' then p.last_seen_at else null end
  from relations r
  join public.profiles p on p.id = r.other_id
  left join totals t on t.user_id = p.id
  order by (r.status = 'accepted') desc, r.created_at desc;
$$;
revoke all on function public.get_lockin_friends() from public, anon;
grant execute on function public.get_lockin_friends() to authenticated;

drop function if exists public.get_lockin_social_feed();
create function public.get_lockin_social_feed()
returns table (
  id uuid, user_id uuid, display_name text, bio text, avatar_url text,
  level integer, frame_tier integer, title text, duration integer, category text,
  rating integer, started_at timestamptz, created_at timestamptz,
  tagged_friend_id uuid, tagged_friend text, session_key text,
  proof_type text, proof_summary text, proof_image_paths jsonb,
  description text, tagged_friend_ids uuid[], pauses integer, pause_duration integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    s.title, s.duration, s.category, s.rating, s.started_at, s.created_at,
    s.tagged_friend_id, coalesce(partners.names, fp.display_name), s.session_key,
    s.proof_type, s.proof_summary, s.proof_image_paths,
    s.description, s.tagged_friend_ids, s.pauses, s.pause_duration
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
revoke all on function public.get_lockin_social_feed() from public, anon;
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
          sh.pauses, sh.pause_duration, sh.created_at, sh.proof_type, sh.proof_summary, sh.proof_image_paths, sh.tagged_friend_ids,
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
revoke all on function public.get_lockin_public_profile(uuid) from public, anon;
grant execute on function public.get_lockin_public_profile(uuid) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
      and schemaname = 'public' and tablename = 'shared_session_comments') then
    alter publication supabase_realtime add table public.shared_session_comments;
  end if;
end;
$$;

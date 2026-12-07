-- Public profiles, friend requests, and voluntarily shared sessions.
-- Run after 20261109_gamification_profiles.sql on an existing project.

alter table public.profiles
  add column if not exists goal text not null default '',
  add column if not exists frame_tier integer default null;
alter table public.profiles alter column frame_tier drop not null;
alter table public.profiles alter column frame_tier set default null;

alter table public.profiles drop constraint if exists profiles_goal_max_length;
alter table public.profiles add constraint profiles_goal_max_length check (char_length(goal) <= 80);
alter table public.profiles drop constraint if exists profiles_frame_tier_range;
alter table public.profiles add constraint profiles_frame_tier_range check (frame_tier is null or frame_tier between 0 and 7);

create table if not exists public.friendships (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  addressee_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at timestamptz not null default now(),
  constraint friendships_distinct_members check (requester_id <> addressee_id),
  constraint friendships_unique_pair unique (requester_id, addressee_id)
);

alter table public.friendships enable row level security;
revoke all on public.friendships from anon, authenticated;
grant select on public.friendships to authenticated;
drop policy if exists "Members read their own friendships" on public.friendships;
create policy "Members read their own friendships"
  on public.friendships for select to authenticated
  using ((select auth.uid()) in (requester_id, addressee_id));

create table if not exists public.shared_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  session_key text not null,
  started_at timestamptz not null,
  title text not null,
  duration integer not null check (duration between 30 and 86400),
  category text not null default 'Deep work',
  rating integer check (rating between 1 and 5),
  tagged_friend_id uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint shared_sessions_unique_owner_session unique (user_id, session_key)
);

create index if not exists shared_sessions_created_at_idx on public.shared_sessions (created_at desc);
alter table public.shared_sessions enable row level security;
revoke all on public.shared_sessions from anon, authenticated;
grant select, delete on public.shared_sessions to authenticated;
drop policy if exists "Members read shared sessions" on public.shared_sessions;
create policy "Members read shared sessions"
  on public.shared_sessions for select to authenticated using (true);
drop policy if exists "Owners remove their shared sessions" on public.shared_sessions;
create policy "Owners remove their shared sessions"
  on public.shared_sessions for delete to authenticated
  using ((select auth.uid()) = user_id);

create or replace function public.send_lockin_friend_request(target_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  request_id uuid;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  if target_id is null or target_id = current_user_id then raise exception 'Choose another member'; end if;
  if not exists (select 1 from public.profiles where id = target_id) then raise exception 'Member not found'; end if;
  if exists (
    select 1 from public.friendships f
    where (f.requester_id = current_user_id and f.addressee_id = target_id)
       or (f.requester_id = target_id and f.addressee_id = current_user_id)
  ) then raise exception 'A relationship already exists'; end if;
  insert into public.friendships (requester_id, addressee_id)
  values (current_user_id, target_id)
  returning id into request_id;
  return request_id;
end;
$$;

create or replace function public.respond_lockin_friend_request(request_id uuid, accept boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if accept then
    update public.friendships set status = 'accepted'
    where id = request_id and addressee_id = auth.uid() and status = 'pending';
  else
    delete from public.friendships
    where id = request_id and addressee_id = auth.uid() and status = 'pending';
  end if;
  return found;
end;
$$;

create or replace function public.remove_lockin_friend(member_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  delete from public.friendships
  where status = 'accepted'
    and ((requester_id = auth.uid() and addressee_id = member_id)
      or (requester_id = member_id and addressee_id = auth.uid()));
  return found;
end;
$$;

create or replace function public.get_lockin_member_search(search_text text)
returns table (
  user_id uuid, display_name text, bio text, avatar_url text, level integer,
  frame_tier integer, total_seconds bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    coalesce(t.total_seconds, 0)::bigint
  from public.profiles p
  left join public.user_data d on d.user_id = p.id
  left join lateral (
    select coalesce(sum(case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
      then (e.value ->> 'duration')::bigint else 0 end), 0) as total_seconds
    from jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
      then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
  ) t on true
  where auth.uid() is not null
    and p.id <> auth.uid()
    and length(trim(coalesce(search_text, ''))) >= 2
    and p.display_name ilike '%' || left(trim(search_text), 40) || '%'
  order by p.display_name
  limit 20;
$$;

create or replace function public.get_lockin_friends()
returns table (
  relationship_id uuid, member_id uuid, display_name text, bio text,
  avatar_url text, level integer, frame_tier integer, total_seconds bigint,
  status text, direction text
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
    coalesce(t.seconds, 0), r.status, r.direction
  from relations r
  join public.profiles p on p.id = r.other_id
  left join totals t on t.user_id = p.id
  order by (r.status = 'accepted') desc, r.created_at desc;
$$;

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
      coalesce(e.value ->> 'date', '') as work_date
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
      from (select sh.id, sh.title, sh.duration, sh.category, sh.rating, sh.started_at,
          sh.created_at, fp.display_name as tagged_friend
        from public.shared_sessions sh
        left join public.profiles fp on fp.id = sh.tagged_friend_id
        where sh.user_id = p.id order by sh.created_at desc limit 10) s
    ), '[]'::jsonb)
  from public.profiles p
  join auth.users u on u.id = p.id
  left join totals t on t.id = p.id
  where auth.uid() is not null and p.id = target_id;
$$;

create or replace function public.share_lockin_session(session_id text, tagged_friend uuid default null)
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
  if tagged_friend is not null and not exists (
    select 1 from public.friendships f where f.status = 'accepted'
      and ((f.requester_id = current_user_id and f.addressee_id = tagged_friend)
        or (f.requester_id = tagged_friend and f.addressee_id = current_user_id))
  ) then raise exception 'Choose an accepted friend'; end if;
  if coalesce(session_data ->> 'startedAt', '') ~ '^[0-9]{1,15}$' then
    start_time := to_timestamp(((session_data ->> 'startedAt')::numeric / 1000)::double precision);
  else
    start_time := now() - make_interval(secs => duration_seconds);
  end if;
  insert into public.shared_sessions (user_id, session_key, started_at, title, duration, category, rating, tagged_friend_id)
  values (current_user_id, session_id, start_time,
    left(coalesce(nullif(session_data ->> 'title', ''), 'Focus session'), 120), duration_seconds,
    left(coalesce(nullif(session_data ->> 'category', ''), 'Deep work'), 40),
    case when session_data ->> 'rating' ~ '^[1-5]$' then (session_data ->> 'rating')::integer else null end,
    tagged_friend)
  on conflict (user_id, session_key) do update set tagged_friend_id = excluded.tagged_friend_id
  returning id into share_id;
  return share_id;
end;
$$;

create or replace function public.get_lockin_social_feed()
returns table (
  id uuid, user_id uuid, display_name text, bio text, avatar_url text,
  level integer, frame_tier integer, title text, duration integer, category text,
  rating integer, started_at timestamptz, created_at timestamptz,
  tagged_friend_id uuid, tagged_friend text
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    s.title, s.duration, s.category, s.rating, s.started_at, s.created_at,
    s.tagged_friend_id, fp.display_name
  from public.shared_sessions s
  join public.profiles p on p.id = s.user_id
  left join public.profiles fp on fp.id = s.tagged_friend_id
  where auth.uid() is not null
  order by s.created_at desc
  limit 50;
$$;

drop function if exists public.get_leaderboard();
create function public.get_leaderboard()
returns table (
  rank bigint, user_id uuid, display_name text, total_seconds bigint,
  is_me boolean, level integer, bio text, avatar_url text, goal text, frame_tier integer
)
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select p.id, p.display_name, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier,
      coalesce(sum(case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0 end), 0)::bigint as seconds
    from public.profiles p
    left join public.user_data d on d.user_id = p.id
    left join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
      then d.payload -> 'sessions' else '[]'::jsonb end) e(value) on true
    group by p.id, p.display_name, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier
  ), ranked as (
    select row_number() over (order by t.seconds desc, t.display_name asc) as position, t.*
    from totals t
  )
  select r.position, r.id, r.display_name, r.seconds, r.id = auth.uid(),
    r.level, r.bio, r.avatar_url, r.goal, r.frame_tier
  from ranked r order by r.position;
$$;

revoke all on function public.send_lockin_friend_request(uuid) from public;
revoke all on function public.respond_lockin_friend_request(uuid, boolean) from public;
revoke all on function public.remove_lockin_friend(uuid) from public;
revoke all on function public.get_lockin_member_search(text) from public;
revoke all on function public.get_lockin_friends() from public;
revoke all on function public.get_lockin_public_profile(uuid) from public;
revoke all on function public.share_lockin_session(text, uuid) from public;
revoke all on function public.get_lockin_social_feed() from public;
revoke all on function public.get_leaderboard() from public;
revoke all on function public.get_leaderboard() from anon;

grant execute on function public.send_lockin_friend_request(uuid) to authenticated;
grant execute on function public.respond_lockin_friend_request(uuid, boolean) to authenticated;
grant execute on function public.remove_lockin_friend(uuid) to authenticated;
grant execute on function public.get_lockin_member_search(text) to authenticated;
grant execute on function public.get_lockin_friends() to authenticated;
grant execute on function public.get_lockin_public_profile(uuid) to authenticated;
grant execute on function public.share_lockin_session(text, uuid) to authenticated;
grant execute on function public.get_lockin_social_feed() to authenticated;
grant execute on function public.get_leaderboard() to authenticated;

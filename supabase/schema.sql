-- Lock In account storage and public focus-hours leaderboard.

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null default 'Lock In member',
  bio text not null default '' check (char_length(bio) <= 10),
  level integer not null default 1 check (level >= 1),
  avatar_url text,
  last_seen_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.user_data (
  user_id uuid primary key references auth.users (id) on delete cascade,
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;
alter table public.user_data enable row level security;

revoke all on public.profiles from anon, authenticated;
grant select, insert, update on public.profiles to authenticated;
drop policy if exists "Users read their own profile" on public.profiles;
create policy "Users read their own profile"
  on public.profiles for select to authenticated
  using ((select auth.uid()) = id);
drop policy if exists "Users create their own profile" on public.profiles;
create policy "Users create their own profile"
  on public.profiles for insert to authenticated
  with check ((select auth.uid()) = id);
drop policy if exists "Users update their own profile" on public.profiles;
create policy "Users update their own profile"
  on public.profiles for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

revoke all on public.user_data from anon, authenticated;
grant select, insert, update on public.user_data to authenticated;
drop policy if exists "Users read their own data" on public.user_data;
create policy "Users read their own data"
  on public.user_data for select to authenticated
  using ((select auth.uid()) = user_id);
drop policy if exists "Users create their own data" on public.user_data;
create policy "Users create their own data"
  on public.user_data for insert to authenticated
  with check ((select auth.uid()) = user_id);
drop policy if exists "Users update their own data" on public.user_data;
create policy "Users update their own data"
  on public.user_data for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-avatars', 'Lock In avatars', true, 524288, array['image/jpeg'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Lock In avatar owners can read objects" on storage.objects;
create policy "Lock In avatar owners can read objects"
  on storage.objects for select to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text));
drop policy if exists "Lock In avatar owners can upload objects" on storage.objects;
create policy "Lock In avatar owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-avatars'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In avatar owners can update objects" on storage.objects;
create policy "Lock In avatar owners can update objects"
  on storage.objects for update to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text))
  with check (
    bucket_id = 'lockin-avatars'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In avatar owners can delete objects" on storage.objects;
create policy "Lock In avatar owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text));

create or replace function public.create_lockin_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(nullif(new.raw_user_meta_data ->> 'display_name', ''), 'Lock In member')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_lockin_user_created on auth.users;
create trigger on_lockin_user_created
  after insert on auth.users
  for each row execute procedure public.create_lockin_profile();

drop function if exists public.get_leaderboard();
create function public.get_leaderboard()
returns table (
  rank bigint,
  display_name text,
  total_seconds bigint,
  is_me boolean,
  level integer,
  bio text,
  avatar_url text
)
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select
      p.id,
      p.display_name,
      p.level,
      p.bio,
      p.avatar_url,
      coalesce(sum(
        case
          when entry.value ->> 'duration' ~ '^[0-9]{1,12}$'
            then (entry.value ->> 'duration')::bigint
          else 0
        end
      ), 0)::bigint as seconds
    from public.profiles as p
    left join public.user_data as d on d.user_id = p.id
    left join lateral jsonb_array_elements(
      case
        when jsonb_typeof(d.payload -> 'sessions') = 'array'
          then d.payload -> 'sessions'
        else '[]'::jsonb
      end
    ) as entry(value) on true
    group by p.id, p.display_name, p.level, p.bio, p.avatar_url
  ), ranked as (
    select
      row_number() over (order by totals.seconds desc, totals.display_name asc) as position,
      totals.id,
      totals.display_name,
      totals.seconds,
      totals.level,
      totals.bio,
      totals.avatar_url
    from totals
  )
  select
    ranked.position,
    ranked.display_name,
    ranked.seconds,
    ranked.id = (select auth.uid()),
    ranked.level,
    ranked.bio,
    ranked.avatar_url
  from ranked
  order by ranked.position;
$$;

revoke all on function public.get_leaderboard() from public;
grant execute on function public.get_leaderboard() to authenticated;

-- Social features for a new project.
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
alter table public.profiles add constraint profiles_frame_tier_range check (frame_tier is null or frame_tier between -1 and 20);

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
  pauses integer not null default 0 check (pauses >= 0),
  pause_duration integer not null default 0 check (pause_duration >= 0),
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

-- Public activity summaries and cosmetic showcase data.
create or replace function public.get_lockin_public_progress(target_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with target as (
    select p.id, coalesce(d.payload, '{}'::jsonb) as payload
    from public.profiles p
    left join public.user_data d on d.user_id = p.id
    where auth.uid() is not null and p.id = target_id
  ), activity as (
    select session_day.work_date,
      sum((entry.value ->> 'duration')::bigint)::bigint as seconds
    from target t
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(t.payload -> 'sessions') = 'array'
        then t.payload -> 'sessions' else '[]'::jsonb end
    ) entry(value)
    cross join lateral (
      select case
        when entry.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          then entry.value ->> 'date'
        when entry.value ->> 'startedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((entry.value ->> 'startedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
        when entry.value ->> 'endedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((entry.value ->> 'endedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
      end as work_date
    ) session_day
    where entry.value ->> 'duration' ~ '^[0-9]{1,12}$'
      and session_day.work_date between to_char(current_date - 181, 'YYYY-MM-DD')
        and to_char(current_date, 'YYYY-MM-DD')
    group by session_day.work_date
    having sum((entry.value ->> 'duration')::bigint) > 0
  )
  select jsonb_build_object(
    'activity', coalesce((
      select jsonb_agg(jsonb_build_object('date', a.work_date, 'seconds', a.seconds) order by a.work_date)
      from activity a
    ), '[]'::jsonb),
    'achievements', case when jsonb_typeof(t.payload -> 'unlocked') = 'object'
      then t.payload -> 'unlocked' else '{}'::jsonb end,
    'cosmetics', case when jsonb_typeof(t.payload -> 'cosmeticsUnlocked') = 'object'
      then t.payload -> 'cosmeticsUnlocked' else '{}'::jsonb end,
    'showcase', coalesce(t.payload #>> '{profile,showcaseCosmetic}', ''),
    'active_days', (select count(*) from activity)
  )
  from target t;
$$;

revoke all on function public.get_lockin_public_progress(uuid) from public;
revoke all on function public.get_lockin_public_progress(uuid) from anon;
grant execute on function public.get_lockin_public_progress(uuid) to authenticated;

-- Private evidence attached to sessions and reactions on voluntarily shared sessions.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-session-evidence', 'Lock In session evidence', false, 1048576, array['image/jpeg'])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy "Lock In evidence owners can read objects"
  on storage.objects for select to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text));
create policy "Lock In evidence owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-session-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
create policy "Lock In evidence owners can update objects"
  on storage.objects for update to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text))
  with check (
    bucket_id = 'lockin-session-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
create policy "Lock In evidence owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text));

create table public.shared_session_reactions (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.shared_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  meme_id text not null check (meme_id in (
    'brain-mode', 'study-gremlin', 'academic-weapon', 'deadline-frog',
    'touch-grass', 'library-ghost', 'sleepy-owl', 'final-boss'
  )),
  created_at timestamptz not null default now(),
  constraint shared_session_reactions_unique unique (session_id, user_id, meme_id)
);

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
create index if not exists shared_session_reactions_session_idx
  on public.shared_session_reactions (session_id);
alter table public.shared_session_reactions enable row level security;
revoke all on public.shared_session_reactions from anon, authenticated;
grant select, insert, delete on public.shared_session_reactions to authenticated;
create policy "Members read shared session reactions"
  on public.shared_session_reactions for select to authenticated using (true);
create policy "Members add own shared session reactions"
  on public.shared_session_reactions for insert to authenticated
  with check ((select auth.uid()) = user_id);
create policy "Members remove own shared session reactions"
  on public.shared_session_reactions for delete to authenticated
  using ((select auth.uid()) = user_id);

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'friendships'
    ) then
      alter publication supabase_realtime add table public.friendships;
    end if;
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public'
        and tablename = 'shared_session_reactions'
    ) then
      alter publication supabase_realtime add table public.shared_session_reactions;
    end if;
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public'
        and tablename = 'shared_session_comments'
    ) then
      alter publication supabase_realtime add table public.shared_session_comments;
    end if;
  end if;
end;
$$;

-- Apply the latest profile, proof-sharing, and activity behavior on new projects.
-- Opt-in public proof, persistent session metadata, and account-lifetime activity.
-- Run after 20261112_frames_proof_reactions.sql on an existing project.

alter table public.profiles drop constraint if exists profiles_frame_tier_range;
alter table public.profiles add constraint profiles_frame_tier_range
  check (frame_tier is null or frame_tier between -1 and 20);

alter table public.shared_sessions
  add column if not exists proof_type text,
  add column if not exists proof_summary text,
  add column if not exists proof_image_paths jsonb not null default '[]'::jsonb;
alter table public.shared_sessions drop constraint if exists shared_sessions_proof_type_check;
alter table public.shared_sessions add constraint shared_sessions_proof_type_check
  check (proof_type is null or proof_type in ('written', 'mental'));
alter table public.shared_sessions drop constraint if exists shared_sessions_proof_image_paths_check;
alter table public.shared_sessions add constraint shared_sessions_proof_image_paths_check
  check (jsonb_typeof(proof_image_paths) = 'array' and jsonb_array_length(proof_image_paths) <= 5);
alter table public.shared_sessions drop constraint if exists shared_sessions_proof_summary_length;
alter table public.shared_sessions add constraint shared_sessions_proof_summary_length
  check (proof_summary is null or char_length(proof_summary) <= 2000);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-shared-evidence', 'Lock In shared session evidence', true, 1048576, array['image/jpeg'])
on conflict (id) do update set
  public = true,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Lock In shared evidence owners can upload objects" on storage.objects;
create policy "Lock In shared evidence owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-shared-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In shared evidence owners can update objects" on storage.objects;
create policy "Lock In shared evidence owners can update objects"
  on storage.objects for update to authenticated
  using (bucket_id = 'lockin-shared-evidence' and owner_id = (select auth.uid()::text))
  with check (
    bucket_id = 'lockin-shared-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In shared evidence owners can delete objects" on storage.objects;
create policy "Lock In shared evidence owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-shared-evidence' and owner_id = (select auth.uid()::text));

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
  on conflict (user_id, session_key) do update set
    started_at = excluded.started_at,
    title = excluded.title,
    duration = excluded.duration,
    category = excluded.category,
    rating = excluded.rating,
    tagged_friend_id = excluded.tagged_friend_id
  returning id into share_id;
  return share_id;
end;
$$;

create or replace function public.set_lockin_shared_session_proof(
  session_id text,
  share_proof boolean,
  public_evidence_paths text[] default '{}'::text[]
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  session_data jsonb;
  private_paths text[] := '{}'::text[];
  public_path text;
  summary text;
  safe_session_id text;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  if not exists (
    select 1 from public.shared_sessions s
    where s.user_id = current_user_id and s.session_key = session_id
  ) then raise exception 'Share the session before setting its proof'; end if;

  if not coalesce(share_proof, false) then
    update public.shared_sessions set proof_type = null, proof_summary = null,
      proof_image_paths = '[]'::jsonb
    where user_id = current_user_id and session_key = session_id;
    return true;
  end if;

  select e.value into session_data
  from public.user_data d
  cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
    then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
  where d.user_id = current_user_id and e.value ->> 'id' = session_id
  limit 1;
  if session_data is null then raise exception 'Session not found'; end if;

  if session_data ->> 'proofType' = 'mental' then
    summary := btrim(coalesce(session_data ->> 'proofSummary', ''));
    if char_length(summary) > 2000 then raise exception 'Learning summary is too long'; end if;
    if cardinality(regexp_split_to_array(summary, '\s+')) < 50 then
      raise exception 'Learning summary needs at least 50 words';
    end if;
    update public.shared_sessions set proof_type = 'mental', proof_summary = summary,
      proof_image_paths = '[]'::jsonb
    where user_id = current_user_id and session_key = session_id;
    return true;
  elsif session_data ->> 'proofType' = 'written' then
    if jsonb_typeof(session_data -> 'proofImages') = 'array' then
      select coalesce(array_agg(value), '{}'::text[]) into private_paths
      from jsonb_array_elements_text(session_data -> 'proofImages') as images(value)
      where value <> '';
    end if;
    if cardinality(private_paths) = 0 and coalesce(session_data ->> 'proofPath', '') <> '' then
      private_paths := array[session_data ->> 'proofPath'];
    end if;
    if cardinality(private_paths) < 1 or cardinality(private_paths) > 5 then
      raise exception 'Written proof must have between one and five photos';
    end if;
    if cardinality(coalesce(public_evidence_paths, '{}'::text[])) <> cardinality(private_paths) then
      raise exception 'Every private proof photo needs a public copy';
    end if;
    safe_session_id := regexp_replace(session_id, '[^A-Za-z0-9_-]', '_', 'g');
    if exists (
      select 1 from unnest(private_paths) as item(path)
      where left(item.path, char_length(current_user_id::text || '/' || safe_session_id || '/proof-'))
          <> (current_user_id::text || '/' || safe_session_id || '/proof-')
        or right(item.path, 4) <> '.jpg'
        or not exists (
          select 1 from storage.objects o
          where o.bucket_id = 'lockin-session-evidence' and o.name = item.path
            and o.owner_id = current_user_id::text
        )
    ) then raise exception 'Private proof photo could not be verified'; end if;
    foreach public_path in array coalesce(public_evidence_paths, '{}'::text[]) loop
      if left(public_path, char_length(current_user_id::text || '/' || safe_session_id || '/public-'))
          <> (current_user_id::text || '/' || safe_session_id || '/public-')
        or right(public_path, 4) <> '.jpg'
        or not exists (
          select 1 from storage.objects o
          where o.bucket_id = 'lockin-shared-evidence' and o.name = public_path
            and o.owner_id = current_user_id::text
        ) then raise exception 'Public proof photo could not be verified'; end if;
    end loop;
    update public.shared_sessions set proof_type = 'written', proof_summary = null,
      proof_image_paths = to_jsonb(public_evidence_paths)
    where user_id = current_user_id and session_key = session_id;
    return true;
  end if;
  raise exception 'Add proof to this session before sharing it';
end;
$$;

drop function if exists public.get_lockin_social_feed();
create function public.get_lockin_social_feed()
returns table (
  id uuid, user_id uuid, display_name text, bio text, avatar_url text,
  level integer, frame_tier integer, title text, duration integer, category text,
  rating integer, started_at timestamptz, created_at timestamptz,
  tagged_friend_id uuid, tagged_friend text, session_key text,
  proof_type text, proof_summary text, proof_image_paths jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    s.title, s.duration, s.category, s.rating, s.started_at, s.created_at,
    s.tagged_friend_id, fp.display_name, s.session_key,
    s.proof_type, s.proof_summary, s.proof_image_paths
  from public.shared_sessions s
  join public.profiles p on p.id = s.user_id
  left join public.profiles fp on fp.id = s.tagged_friend_id
  where auth.uid() is not null
  order by s.created_at desc
  limit 50;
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
      from (select sh.id, sh.session_key, sh.title, sh.duration, sh.category, sh.rating, sh.started_at,
          sh.created_at, sh.proof_type, sh.proof_summary, sh.proof_image_paths,
          fp.display_name as tagged_friend
        from public.shared_sessions sh
        left join public.profiles fp on fp.id = sh.tagged_friend_id
        where sh.user_id = p.id order by sh.created_at desc limit 10) s
    ), '[]'::jsonb)
  from public.profiles p
  join auth.users u on u.id = p.id
  left join totals t on t.id = p.id
  where auth.uid() is not null and p.id = target_id;
$$;

create or replace function public.get_lockin_public_progress(target_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with target as (
    select p.id, coalesce(d.payload, '{}'::jsonb) as payload, u.created_at::date - 1 as joined_date
    from public.profiles p
    join auth.users u on u.id = p.id
    left join public.user_data d on d.user_id = p.id
    where auth.uid() is not null and p.id = target_id
  ), activity as (
    select session_day.work_date,
      sum((entry.value ->> 'duration')::bigint)::bigint as seconds
    from target t
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(t.payload -> 'sessions') = 'array'
        then t.payload -> 'sessions' else '[]'::jsonb end
    ) entry(value)
    cross join lateral (
      select case
        when entry.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          then entry.value ->> 'date'
        when entry.value ->> 'startedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((entry.value ->> 'startedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
        when entry.value ->> 'endedAt' ~ '^[0-9]{1,15}$'
          then to_char(to_timestamp(((entry.value ->> 'endedAt')::numeric / 1000)::double precision) at time zone 'UTC', 'YYYY-MM-DD')
      end as work_date
    ) session_day
    where entry.value ->> 'duration' ~ '^[0-9]{1,12}$'
      and session_day.work_date between to_char(t.joined_date, 'YYYY-MM-DD')
        and to_char(current_date + 1, 'YYYY-MM-DD')
    group by session_day.work_date
    having sum((entry.value ->> 'duration')::bigint) > 0
  )
  select jsonb_build_object(
    'activity', coalesce((
      select jsonb_agg(jsonb_build_object('date', a.work_date, 'seconds', a.seconds) order by a.work_date)
      from activity a
    ), '[]'::jsonb),
    'achievements', case when jsonb_typeof(t.payload -> 'unlocked') = 'object'
      then t.payload -> 'unlocked' else '{}'::jsonb end,
    'cosmetics', case when jsonb_typeof(t.payload -> 'cosmeticsUnlocked') = 'object'
      then t.payload -> 'cosmeticsUnlocked' else '{}'::jsonb end,
    'showcase', coalesce(t.payload #>> '{profile,showcaseCosmetic}', ''),
    'active_days', (select count(*) from activity)
  )
  from target t;
$$;

revoke all on function public.share_lockin_session(text, uuid) from public;
revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from public;
revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from anon;
revoke all on function public.get_lockin_social_feed() from public;
revoke all on function public.get_lockin_social_feed() from anon;
grant execute on function public.share_lockin_session(text, uuid) to authenticated;
grant execute on function public.set_lockin_shared_session_proof(text, boolean, text[]) to authenticated;
grant execute on function public.get_lockin_social_feed() to authenticated;
revoke all on function public.get_lockin_public_profile(uuid) from public;
revoke all on function public.get_lockin_public_profile(uuid) from anon;
grant execute on function public.get_lockin_public_profile(uuid) to authenticated;
revoke all on function public.get_lockin_public_progress(uuid) from public;
revoke all on function public.get_lockin_public_progress(uuid) from anon;
grant execute on function public.get_lockin_public_progress(uuid) to authenticated;


-- Apply unlimited proof gallery behavior on new projects.

-- Remove the five-photo proof cap for existing projects. Run after 20261113_public_evidence_lifetime_activity.sql.

alter table public.shared_sessions drop constraint if exists shared_sessions_proof_image_paths_check;
alter table public.shared_sessions add constraint shared_sessions_proof_image_paths_check
  check (jsonb_typeof(proof_image_paths) = 'array');

create or replace function public.set_lockin_shared_session_proof(
  session_id text,
  share_proof boolean,
  public_evidence_paths text[] default '{}'::text[]
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  session_data jsonb;
  private_paths text[] := '{}'::text[];
  public_path text;
  summary text;
  safe_session_id text;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  if not exists (
    select 1 from public.shared_sessions s
    where s.user_id = current_user_id and s.session_key = session_id
  ) then raise exception 'Share the session before setting its proof'; end if;

  if not coalesce(share_proof, false) then
    update public.shared_sessions set proof_type = null, proof_summary = null,
      proof_image_paths = '[]'::jsonb
    where user_id = current_user_id and session_key = session_id;
    return true;
  end if;

  select e.value into session_data
  from public.user_data d
  cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
    then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
  where d.user_id = current_user_id and e.value ->> 'id' = session_id
  limit 1;
  if session_data is null then raise exception 'Session not found'; end if;

  if session_data ->> 'proofType' = 'mental' then
    summary := btrim(coalesce(session_data ->> 'proofSummary', ''));
    if char_length(summary) > 2000 then raise exception 'Learning summary is too long'; end if;
    if cardinality(regexp_split_to_array(summary, '\s+')) < 50 then
      raise exception 'Learning summary needs at least 50 words';
    end if;
    update public.shared_sessions set proof_type = 'mental', proof_summary = summary,
      proof_image_paths = '[]'::jsonb
    where user_id = current_user_id and session_key = session_id;
    return true;
  elsif session_data ->> 'proofType' = 'written' then
    if jsonb_typeof(session_data -> 'proofImages') = 'array' then
      select coalesce(array_agg(value), '{}'::text[]) into private_paths
      from jsonb_array_elements_text(session_data -> 'proofImages') as images(value)
      where value <> '';
    end if;
    if cardinality(private_paths) = 0 and coalesce(session_data ->> 'proofPath', '') <> '' then
      private_paths := array[session_data ->> 'proofPath'];
    end if;
    if cardinality(private_paths) < 1 then
      raise exception 'Written proof needs at least one photo';
    end if;
    if cardinality(coalesce(public_evidence_paths, '{}'::text[])) <> cardinality(private_paths) then
      raise exception 'Every private proof photo needs a public copy';
    end if;
    safe_session_id := regexp_replace(session_id, '[^A-Za-z0-9_-]', '_', 'g');
    if exists (
      select 1 from unnest(private_paths) as item(path)
      where left(item.path, char_length(current_user_id::text || '/' || safe_session_id || '/proof-'))
          <> (current_user_id::text || '/' || safe_session_id || '/proof-')
        or right(item.path, 4) <> '.jpg'
        or not exists (
          select 1 from storage.objects o
          where o.bucket_id = 'lockin-session-evidence' and o.name = item.path
            and o.owner_id = current_user_id::text
        )
    ) then raise exception 'Private proof photo could not be verified'; end if;
    foreach public_path in array coalesce(public_evidence_paths, '{}'::text[]) loop
      if left(public_path, char_length(current_user_id::text || '/' || safe_session_id || '/public-'))
          <> (current_user_id::text || '/' || safe_session_id || '/public-')
        or right(public_path, 4) <> '.jpg'
        or not exists (
          select 1 from storage.objects o
          where o.bucket_id = 'lockin-shared-evidence' and o.name = public_path
            and o.owner_id = current_user_id::text
        ) then raise exception 'Public proof photo could not be verified'; end if;
    end loop;
    update public.shared_sessions set proof_type = 'written', proof_summary = null,
      proof_image_paths = to_jsonb(public_evidence_paths)
    where user_id = current_user_id and session_key = session_id;
    return true;
  end if;
  raise exception 'Add proof to this session before sharing it';
end;
$$;

revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from public;
revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from anon;
grant execute on function public.set_lockin_shared_session_proof(text, boolean, text[]) to authenticated;


-- Apply multiple focus partners, public descriptions, and one-time share rewards.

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
  description text, tagged_friend_ids uuid[], pauses integer, pause_duration integer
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
          sh.pauses, sh.pause_duration,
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

-- Friend-only Realtime Presence, with one private channel per member.

drop policy if exists "Lock In friends can read presence" on realtime.messages;
drop policy if exists "Lock In members can publish own presence" on realtime.messages;
drop policy if exists "Lock In members can read presence" on realtime.messages;
drop policy if exists "Lock In members can publish presence" on realtime.messages;

create or replace function public.lockin_presence_target_id()
returns uuid
language sql
stable
set search_path = ''
as $$
  select case
    when (select realtime.topic()) ~* '^lockin-presence:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then substring((select realtime.topic()) from 17)::uuid
    else null
  end;
$$;
revoke all on function public.lockin_presence_target_id() from public, anon;
grant execute on function public.lockin_presence_target_id() to authenticated;

create policy "Lock In members can read presence"
  on realtime.messages for select to authenticated
  using (
    extension = 'presence'
    and (
      (select public.lockin_presence_target_id()) = (select auth.uid())
      or exists (
        select 1 from public.friendships f
        where f.status = 'accepted'
          and (
            (f.requester_id = (select auth.uid()) and f.addressee_id = (select public.lockin_presence_target_id()))
            or (f.addressee_id = (select auth.uid()) and f.requester_id = (select public.lockin_presence_target_id()))
          )
      )
    )
  );

create policy "Lock In members can publish presence"
  on realtime.messages for insert to authenticated
  with check (
    extension = 'presence'
    and (select public.lockin_presence_target_id()) = (select auth.uid())
  );

create or replace function public.lockin_level_for_xp(total_xp bigint)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
begin
  return least(500::bigint, 1 + greatest(coalesce(total_xp, 0), 0) / 256)::integer;
end;
$$;
revoke all on function public.lockin_level_for_xp(bigint) from public;

alter table public.profiles drop constraint if exists profiles_level_positive;
alter table public.profiles drop constraint if exists profiles_level_range;
alter table public.profiles add constraint profiles_level_range check (level between 1 and 500);
alter table public.profiles drop constraint if exists profiles_frame_tier_range;
alter table public.profiles add constraint profiles_frame_tier_range
  check (frame_tier is null or frame_tier between -1 and 100);
alter table public.profiles alter column frame_tier set default -1;
update public.profiles set frame_tier = -1 where frame_tier is null;

-- Public handles, profile banners, stable session tags, and grouped inbox feeds.

alter table public.profiles
  add column if not exists username text,
  add column if not exists banner_url text,
  add column if not exists banner_preset text not null default 'none';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-avatars', 'Lock In avatars', true, 10485760, array['image/jpeg','image/png','image/gif','image/webp'])
on conflict (id) do update set
  public = true,
  file_size_limit = 10485760,
  allowed_mime_types = array['image/jpeg','image/png','image/gif','image/webp'];

create unique index if not exists profiles_username_lower_unique
  on public.profiles (lower(username)) where username is not null;

alter table public.profiles drop constraint if exists profiles_username_format;
alter table public.profiles add constraint profiles_username_format
  check (username is null or username ~ '^[a-z0-9_]{3,24}$');

alter table public.profiles drop constraint if exists profiles_banner_preset_valid;
alter table public.profiles add constraint profiles_banner_preset_valid
  check (banner_preset in ('none', 'slate', 'minimal-card', 'uploaded'));

alter table public.shared_sessions add column if not exists session_tag text;
update public.shared_sessions shared
set session_tag = upper(session_row.value ->> 'sessionTag')
from public.user_data data
cross join lateral jsonb_array_elements(case
  when jsonb_typeof(data.payload -> 'sessions') = 'array' then data.payload -> 'sessions'
  else '[]'::jsonb end) session_row(value)
where shared.session_tag is null
  and data.user_id = shared.user_id
  and session_row.value ->> 'id' = shared.session_key
  and session_row.value ->> 'sessionTag' ~* '^LK-[0-9]{6}-[A-Z0-9]{8}$';
update public.shared_sessions
set session_tag = 'LK-' || to_char(created_at at time zone 'UTC', 'YYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))
where session_tag is null;
create unique index if not exists shared_sessions_session_tag_unique
  on public.shared_sessions(session_tag) where session_tag is not null;

create or replace function public.set_lockin_username(new_username text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  normalized text := lower(btrim(coalesce(new_username, '')));
  current_name text;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  if normalized !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'Use 3 to 24 letters, numbers, or underscores';
  end if;
  select display_name into current_name from public.profiles where id = current_user_id;
  insert into public.profiles(id, display_name, username, updated_at)
  values(current_user_id, coalesce(nullif(current_name, ''), 'Lock In member'), normalized, now())
  on conflict (id) do update set username = excluded.username, updated_at = now();
  return normalized;
exception
  when unique_violation then raise exception 'That username is already taken';
end;
$$;

create or replace function public.get_lockin_public_user_profiles(target_user_ids uuid[])
returns table(user_id uuid, username text, banner_url text, banner_preset text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.username, p.banner_url, p.banner_preset
  from public.profiles p
  where auth.uid() is not null and p.id = any(coalesce(target_user_ids, '{}'::uuid[]));
$$;

create or replace function public.get_lockin_shared_session_tags(target_session_ids uuid[])
returns table(session_id uuid, session_tag text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.session_tag
  from public.shared_sessions s
  where auth.uid() is not null and s.id = any(coalesce(target_session_ids, '{}'::uuid[]));
$$;

create or replace function public.get_lockin_friend_records()
returns table(session_id uuid, user_id uuid, display_name text, title text, duration integer, created_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  with visible_records as (
    select s.id, s.user_id, p.display_name, s.title, s.duration, s.created_at,
      row_number() over (partition by s.user_id order by s.duration desc, s.created_at desc, s.id desc) as best_rank
    from public.shared_sessions s
    join public.profiles p on p.id = s.user_id
    where auth.uid() is not null
      and s.created_at >= now() - interval '30 days'
      and exists (
        select 1 from public.friendships f
        where f.status = 'accepted'
          and ((f.requester_id = auth.uid() and f.addressee_id = s.user_id)
            or (f.addressee_id = auth.uid() and f.requester_id = s.user_id))
      )
      and not exists (
        select 1 from public.shared_sessions older
        where older.user_id = s.user_id and older.created_at < s.created_at and older.duration >= s.duration
      )
  )
  select r.id, r.user_id, r.display_name, r.title, r.duration, r.created_at
  from visible_records r where r.best_rank = 1;
$$;

create or replace function public.get_lockin_club_notifications()
returns table(id uuid, club_name text, display_name text, body text, created_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select m.id, c.name, p.display_name, m.body, m.created_at
  from public.club_messages m
  join public.clubs c on c.id = m.club_id
  join public.profiles p on p.id = m.user_id
  where auth.uid() is not null
    and m.user_id <> auth.uid()
    and m.created_at >= now() - interval '14 days'
    and exists(select 1 from public.club_members mine where mine.club_id = m.club_id and mine.user_id = auth.uid())
  order by m.created_at desc
  limit 50;
$$;

create or replace function public.share_lockin_session(session_id text, tagged_friends uuid[] default '{}'::uuid[])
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
  has_proof boolean := false;
  session_tag_value text;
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

  has_proof := (
    session_data ->> 'proofType' = 'mental'
    and cardinality(regexp_split_to_array(btrim(coalesce(session_data ->> 'proofSummary', '')), '\s+')) >= 50
  ) or (
    session_data ->> 'proofType' = 'written'
    and (coalesce(jsonb_array_length(case when jsonb_typeof(session_data -> 'proofImages') = 'array' then session_data -> 'proofImages' else '[]'::jsonb end), 0) > 0
      or coalesce(session_data ->> 'proofPath', '') <> '')
  );
  if not has_proof and not exists (
    select 1 from public.shared_sessions s where s.user_id = current_user_id and s.session_key = session_id and s.proof_type is not null
  ) then raise exception 'Add a valid written or learning proof before sharing this session'; end if;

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
  session_tag_value := left(coalesce(nullif(session_data ->> 'sessionTag', ''),
    'LK-' || to_char(start_time at time zone 'UTC', 'YYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))), 32);
  insert into public.shared_sessions (
    user_id, session_key, session_tag, started_at, title, duration, category, rating,
    tagged_friend_id, tagged_friend_ids, description
  ) values (
    current_user_id, session_id, session_tag_value, start_time,
    left(coalesce(nullif(session_data ->> 'title', ''), 'Focus session'), 120), duration_seconds,
    left(coalesce(nullif(session_data ->> 'category', ''), 'Deep work'), 40),
    case when session_data ->> 'rating' ~ '^[1-5]$' then (session_data ->> 'rating')::integer else null end,
    partner_ids[1], partner_ids, session_description
  ) on conflict (user_id, session_key) do update set
    session_tag = coalesce(public.shared_sessions.session_tag, excluded.session_tag),
    started_at = excluded.started_at, title = excluded.title, duration = excluded.duration,
    category = excluded.category, rating = excluded.rating, tagged_friend_id = excluded.tagged_friend_id,
    tagged_friend_ids = excluded.tagged_friend_ids, description = excluded.description
  returning id into share_id;
  return share_id;
end;
$$;

revoke all on function public.set_lockin_username(text) from public, anon;
revoke all on function public.get_lockin_public_user_profiles(uuid[]) from public, anon;
revoke all on function public.get_lockin_shared_session_tags(uuid[]) from public, anon;
revoke all on function public.get_lockin_friend_records() from public, anon;
revoke all on function public.get_lockin_club_notifications() from public, anon;
revoke all on function public.share_lockin_session(text, uuid[]) from public, anon;
grant execute on function public.set_lockin_username(text) to authenticated;
grant execute on function public.get_lockin_public_user_profiles(uuid[]) to authenticated;
grant execute on function public.get_lockin_shared_session_tags(uuid[]) to authenticated;
grant execute on function public.get_lockin_friend_records() to authenticated;
grant execute on function public.get_lockin_club_notifications() to authenticated;
grant execute on function public.share_lockin_session(text, uuid[]) to authenticated;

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

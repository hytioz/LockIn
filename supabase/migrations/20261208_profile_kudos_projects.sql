create table if not exists public.shared_session_kudos (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.shared_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint shared_session_kudos_unique unique (session_id, user_id)
);

create index if not exists shared_session_kudos_session_idx
  on public.shared_session_kudos (session_id);
alter table public.shared_session_kudos enable row level security;
revoke all on public.shared_session_kudos from anon, authenticated;
grant select, insert, delete on public.shared_session_kudos to authenticated;
drop policy if exists "Members read shared session kudos" on public.shared_session_kudos;
create policy "Members read shared session kudos"
  on public.shared_session_kudos for select to authenticated using (true);
drop policy if exists "Members add own shared session kudos" on public.shared_session_kudos;
create policy "Members add own shared session kudos"
  on public.shared_session_kudos for insert to authenticated
  with check ((select auth.uid()) = user_id);
drop policy if exists "Members remove own shared session kudos" on public.shared_session_kudos;
create policy "Members remove own shared session kudos"
  on public.shared_session_kudos for delete to authenticated
  using ((select auth.uid()) = user_id);

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
      and schemaname = 'public' and tablename = 'shared_session_kudos') then
    alter publication supabase_realtime add table public.shared_session_kudos;
  end if;
end;
$$;

drop function if exists public.get_lockin_social_feed();
create function public.get_lockin_social_feed()
returns table (
  id uuid, user_id uuid, display_name text, bio text, avatar_url text,
  level integer, frame_tier integer, title text, duration integer, category text,
  project_name text, rating integer, started_at timestamptz, created_at timestamptz,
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
    s.title, s.duration, s.category, project.name, s.rating, s.started_at, s.created_at,
    s.tagged_friend_id, coalesce(partners.names, fp.display_name), s.session_key,
    s.proof_type, s.proof_summary, s.proof_image_paths,
    s.description, s.tagged_friend_ids, s.pauses, s.pause_duration
  from public.shared_sessions s
  join public.profiles p on p.id = s.user_id
  left join public.profiles fp on fp.id = s.tagged_friend_id
  left join public.user_data ud on ud.user_id = s.user_id
  left join lateral (
    select project_row.value ->> 'name' as name
    from jsonb_array_elements(case when jsonb_typeof(ud.payload -> 'sessions') = 'array'
      then ud.payload -> 'sessions' else '[]'::jsonb end) session_row(value)
    join jsonb_array_elements(case when jsonb_typeof(ud.payload -> 'projects') = 'array'
      then ud.payload -> 'projects' else '[]'::jsonb end) project_row(value)
      on project_row.value ->> 'id' = session_row.value ->> 'projectId'
    where session_row.value ->> 'id' = s.session_key
    limit 1
  ) project on true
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
          project.name as project_name,
          coalesce(partners.names, fp.display_name) as tagged_friend
        from public.shared_sessions sh
        left join public.profiles fp on fp.id = sh.tagged_friend_id
        left join public.user_data ud on ud.user_id = sh.user_id
        left join lateral (
          select project_row.value ->> 'name' as name
          from jsonb_array_elements(case when jsonb_typeof(ud.payload -> 'sessions') = 'array'
            then ud.payload -> 'sessions' else '[]'::jsonb end) session_row(value)
          join jsonb_array_elements(case when jsonb_typeof(ud.payload -> 'projects') = 'array'
            then ud.payload -> 'projects' else '[]'::jsonb end) project_row(value)
            on project_row.value ->> 'id' = session_row.value ->> 'projectId'
          where session_row.value ->> 'id' = sh.session_key
          limit 1
        ) project on true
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

-- Public activity summaries and cosmetic showcase data.
-- Run after 20261110_social_profiles.sql on an existing project.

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


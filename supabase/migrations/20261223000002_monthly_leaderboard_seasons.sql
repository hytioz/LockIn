-- Monthly Lock In leaderboard seasons and automatically calculated season champions.
create or replace function public.get_lockin_monthly_leaderboard(
  p_scope text default 'all',
  p_season_start date default date_trunc('month', current_date)::date
)
returns table(
  rank bigint, user_id uuid, display_name text, total_seconds bigint, is_me boolean,
  level integer, bio text, avatar_url text, goal text, frame_tier integer,
  entry_type text, member_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  selected_scope text := case when p_scope in ('friends', 'clubs') then p_scope else 'all' end;
  month_start date := date_trunc('month', coalesce(p_season_start, current_date)::timestamp)::date;
begin
  if current_user_id is null then raise exception 'Sign in required'; end if;
  return query
  with session_rows as (
    select d.user_id,
      case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0::bigint end as duration,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
        when e.value ->> 'startedAt' ~ '^[0-9]{10,15}$' then
          to_timestamp((case when (e.value ->> 'startedAt')::numeric > 99999999999
            then (e.value ->> 'startedAt')::numeric / 1000 else (e.value ->> 'startedAt')::numeric end)::double precision)::date
        else null::date
      end as session_date
    from public.user_data d
    cross join lateral jsonb_array_elements(case
      when jsonb_typeof(d.payload -> 'sessions') = 'array' then d.payload -> 'sessions'
      else '[]'::jsonb end) e(value)
  ), user_totals as (
    select p.id, p.display_name,
      coalesce(sum(s.duration) filter (where s.session_date >= month_start and s.session_date < month_start + interval '1 month'),0)::bigint as seconds,
      p.id = current_user_id as is_me, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier
    from public.profiles p
    left join session_rows s on s.user_id = p.id
    where selected_scope <> 'clubs'
      and (selected_scope <> 'friends' or p.id = current_user_id or exists (
        select 1 from public.friendships f where f.status = 'accepted'
          and ((f.requester_id = current_user_id and f.addressee_id = p.id)
            or (f.addressee_id = current_user_id and f.requester_id = p.id))
      ))
    group by p.id, p.display_name, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier
  ), club_totals as (
    select c.id, c.name, c.photo_url,
      coalesce(sum(s.duration) filter (where s.session_date >= month_start and s.session_date < month_start + interval '1 month'),0)::bigint as seconds,
      exists(select 1 from public.club_members mine where mine.club_id = c.id and mine.user_id = current_user_id) as is_me,
      count(distinct cm.user_id)::bigint as members
    from public.clubs c
    left join public.club_members cm on cm.club_id = c.id
    left join session_rows s on s.user_id = cm.user_id
    where selected_scope = 'clubs'
    group by c.id, c.name, c.photo_url
  ), entries as (
    select u.id, u.display_name, u.seconds, u.is_me, u.level, u.bio, u.avatar_url,
      u.goal, u.frame_tier, 'member'::text as entry_type, null::bigint as member_count
    from user_totals u
    union all
    select c.id, c.name, c.seconds, c.is_me, null::integer, null::text, c.photo_url,
      ''::text, null::integer, 'club'::text, c.members from club_totals c
  ), ranked as (
    select row_number() over (order by e.seconds desc, e.display_name asc, e.id asc) as position, e.* from entries e
  )
  select r.position, r.id, r.display_name, r.seconds, r.is_me,
    r.level, r.bio, r.avatar_url, r.goal, r.frame_tier, r.entry_type, r.member_count
  from ranked r order by r.position;
end;
$$;

create or replace function public.get_lockin_season_trophy_counts()
returns table(user_id uuid, trophy_count bigint)
language sql
stable
security definer
set search_path = ''
as $$
  with session_rows as (
    select d.user_id,
      case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0::bigint end as duration,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
        when e.value ->> 'startedAt' ~ '^[0-9]{10,15}$' then
          to_timestamp((case when (e.value ->> 'startedAt')::numeric > 99999999999
            then (e.value ->> 'startedAt')::numeric / 1000 else (e.value ->> 'startedAt')::numeric end)::double precision)::date
        else null::date
      end as session_date
    from public.user_data d
    cross join lateral jsonb_array_elements(case
      when jsonb_typeof(d.payload -> 'sessions') = 'array' then d.payload -> 'sessions'
      else '[]'::jsonb end) e(value)
  ), monthly_totals as (
    select s.user_id, date_trunc('month', s.session_date::timestamp)::date as season_start,
      sum(s.duration)::bigint as seconds, p.display_name
    from session_rows s
    join public.profiles p on p.id = s.user_id
    where s.session_date is not null
      and s.session_date >= date '2026-12-01'
      and s.session_date < date_trunc('month', current_date::timestamp)::date
    group by s.user_id, date_trunc('month', s.session_date::timestamp)::date, p.display_name
  ), champions as (
    select user_id, row_number() over (partition by season_start order by seconds desc, display_name asc, user_id asc) as season_rank
    from monthly_totals
  )
  select c.user_id, count(*)::bigint as trophy_count
  from champions c
  where c.season_rank = 1 and auth.uid() is not null
  group by c.user_id;
$$;

create or replace function public.get_lockin_season_trophies()
returns table(
  user_id uuid, season_start date, season_type text, season_rank bigint,
  total_seconds bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  with session_rows as (
    select d.user_id,
      case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0::bigint end as duration,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
        when e.value ->> 'startedAt' ~ '^[0-9]{10,15}$' then
          to_timestamp((case when (e.value ->> 'startedAt')::numeric > 99999999999
            then (e.value ->> 'startedAt')::numeric / 1000 else (e.value ->> 'startedAt')::numeric end)::double precision)::date
        else null::date
      end as session_date
    from public.user_data d
    cross join lateral jsonb_array_elements(case
      when jsonb_typeof(d.payload -> 'sessions') = 'array' then d.payload -> 'sessions'
      else '[]'::jsonb end) e(value)
  ), monthly_totals as (
    select s.user_id, date_trunc('month', s.session_date::timestamp)::date as season_start,
      sum(s.duration)::bigint as seconds, p.display_name
    from session_rows s
    join public.profiles p on p.id = s.user_id
    where s.session_date is not null
      and s.session_date >= date '2026-12-01'
      and s.session_date < date_trunc('month', current_date::timestamp)::date
    group by s.user_id, date_trunc('month', s.session_date::timestamp)::date, p.display_name
  ), ranked as (
    select user_id, season_start, seconds,
      row_number() over (partition by season_start order by seconds desc, display_name asc, user_id asc) as season_rank
    from monthly_totals
  )
  select r.user_id, r.season_start,
    case when r.season_start = date '2026-12-01' then 'beta' else 'official' end,
    r.season_rank, r.seconds
  from ranked r
  where r.season_rank = 1 and auth.uid() is not null
  order by r.season_start desc;
$$;

revoke all on function public.get_lockin_monthly_leaderboard(text, date) from public, anon;
revoke all on function public.get_lockin_season_trophy_counts() from public, anon;
revoke all on function public.get_lockin_season_trophies() from public, anon;
grant execute on function public.get_lockin_monthly_leaderboard(text, date) to authenticated;
grant execute on function public.get_lockin_season_trophy_counts() to authenticated;
grant execute on function public.get_lockin_season_trophies() to authenticated;

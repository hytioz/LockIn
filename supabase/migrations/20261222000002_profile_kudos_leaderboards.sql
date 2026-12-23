-- Profile friend directories, detailed session kudos, and period-aware leaderboards.

create or replace function public.get_lockin_profile_friends(target_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  current_user_id uuid := auth.uid();
  friend_total bigint := 0;
  friend_rows jsonb := '[]'::jsonb;
begin
  if current_user_id is null or target_id is null then
    raise exception 'Sign in required';
  end if;

  select count(*)::bigint into friend_total
  from public.friendships f
  where f.status = 'accepted'
    and (f.requester_id = target_id or f.addressee_id = target_id);

  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', friends.id,
    'display_name', friends.display_name,
    'avatar_url', friends.avatar_url,
    'level', friends.level
  ) order by friends.display_name), '[]'::jsonb)
  into friend_rows
  from (
    select distinct p.id, p.display_name, p.avatar_url, p.level
    from public.friendships target_friendship
    join public.profiles p on p.id = case
      when target_friendship.requester_id = target_id then target_friendship.addressee_id
      else target_friendship.requester_id
    end
    where target_friendship.status = 'accepted'
      and target_id in (target_friendship.requester_id, target_friendship.addressee_id)
      and (
        target_id = current_user_id
        or exists (
          select 1 from public.friendships mutual_friendship
          where mutual_friendship.status = 'accepted'
            and ((mutual_friendship.requester_id = current_user_id and mutual_friendship.addressee_id = p.id)
              or (mutual_friendship.addressee_id = current_user_id and mutual_friendship.requester_id = p.id))
        )
      )
  ) friends;

  return jsonb_build_object('friend_count', friend_total, 'friends', friend_rows);
end;
$$;

create or replace function public.get_lockin_kudos_profiles(target_user_ids uuid[])
returns table(user_id uuid, display_name text, avatar_url text, level integer)
language sql
stable
security definer
set search_path = ''
as $$
  select distinct p.id, p.display_name, p.avatar_url, p.level
  from public.profiles p
  join public.shared_session_kudos k on k.user_id = p.id
  join public.shared_sessions s on s.id = k.session_id
  where auth.uid() is not null
    and p.id = any(coalesce(target_user_ids, '{}'::uuid[]));
$$;

create or replace function public.get_lockin_leaderboard(p_period text default 'all', p_scope text default 'all')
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
  selected_period text := case when p_period in ('week', 'month') then p_period else 'all' end;
  selected_scope text := case when p_scope in ('friends', 'clubs') then p_scope else 'all' end;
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
      coalesce(sum(s.duration) filter (where selected_period = 'all'
        or (selected_period = 'week' and s.session_date >= date_trunc('week', current_date::timestamp)::date)
        or (selected_period = 'month' and s.session_date >= date_trunc('month', current_date::timestamp)::date)), 0)::bigint as seconds,
      p.id = current_user_id as is_me, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier
    from public.profiles p
    left join session_rows s on s.user_id = p.id
    where selected_scope <> 'clubs'
      and (selected_scope <> 'friends' or p.id = current_user_id or exists (
        select 1 from public.friendships f
        where f.status = 'accepted'
          and ((f.requester_id = current_user_id and f.addressee_id = p.id)
            or (f.addressee_id = current_user_id and f.requester_id = p.id))
      ))
    group by p.id, p.display_name, p.level, p.bio, p.avatar_url, p.goal, p.frame_tier
  ), club_totals as (
    select c.id, c.name, c.photo_url,
      coalesce(sum(s.duration) filter (where selected_period = 'all'
        or (selected_period = 'week' and s.session_date >= date_trunc('week', current_date::timestamp)::date)
        or (selected_period = 'month' and s.session_date >= date_trunc('month', current_date::timestamp)::date)), 0)::bigint as seconds,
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
      ''::text, null::integer, 'club'::text, c.members
    from club_totals c
  ), ranked as (
    select row_number() over (order by e.seconds desc, e.display_name asc) as position, e.*
    from entries e
  )
  select r.position, r.id, r.display_name, r.seconds, r.is_me,
    r.level, r.bio, r.avatar_url, r.goal, r.frame_tier, r.entry_type, r.member_count
  from ranked r order by r.position;
end;
$$;

revoke all on function public.get_lockin_profile_friends(uuid) from public, anon;
revoke all on function public.get_lockin_kudos_profiles(uuid[]) from public, anon;
revoke all on function public.get_lockin_leaderboard(text, text) from public, anon;
grant execute on function public.get_lockin_profile_friends(uuid) to authenticated;
grant execute on function public.get_lockin_kudos_profiles(uuid[]) to authenticated;
grant execute on function public.get_lockin_leaderboard(text, text) to authenticated;

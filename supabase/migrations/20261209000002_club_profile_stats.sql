-- Add broader, member-safe statistics to the private club detail response.

create or replace function public.get_lockin_club_detail(target_club_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.club_members
    where club_id = target_club_id and user_id = auth.uid()
  ) then raise exception 'Club membership required'; end if;

  with session_rows as (
    select cm.user_id,
      case when e.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (e.value ->> 'duration')::bigint else 0 end as duration,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          then (e.value ->> 'date')::date
        when e.value ->> 'startedAt' ~ '^[0-9]{1,15}$'
          then to_timestamp(((e.value ->> 'startedAt')::numeric / 1000)::double precision)::date
        when e.value ->> 'endedAt' ~ '^[0-9]{1,15}$'
          then to_timestamp(((e.value ->> 'endedAt')::numeric / 1000)::double precision)::date
        else null
      end as work_date
    from public.club_members cm
    left join public.user_data d on d.user_id = cm.user_id
    left join lateral jsonb_array_elements(
      case when jsonb_typeof(d.payload -> 'sessions') = 'array'
        then d.payload -> 'sessions' else '[]'::jsonb end
    ) e(value) on true
    where cm.club_id = target_club_id
  ), stats as (
    select coalesce(sum(duration), 0)::bigint as total_seconds,
      coalesce(sum(duration) filter (where work_date >= date_trunc('week', current_date)::date
        and work_date < date_trunc('week', current_date)::date + 7), 0)::bigint as weekly_seconds,
      count(*) filter (where duration > 0 and work_date >= date_trunc('week', current_date)::date
        and work_date < date_trunc('week', current_date)::date + 7)::integer as sessions_this_week,
      count(distinct user_id) filter (where duration > 0 and work_date >= date_trunc('week', current_date)::date
        and work_date < date_trunc('week', current_date)::date + 7)::integer as active_members_this_week,
      coalesce(max(duration), 0)::bigint as longest_session_seconds
    from session_rows
  )
  select jsonb_build_object(
    'club', to_jsonb(c),
    'stats', (select to_jsonb(st) from stats st),
    'members', coalesce((select jsonb_agg(jsonb_build_object(
      'user_id', p.id, 'display_name', p.display_name, 'avatar_url', p.avatar_url,
      'role', m.role, 'joined_at', m.joined_at
    ) order by case when m.role = 'leader' then 0 else 1 end, p.display_name)
      from public.club_members m join public.profiles p on p.id = m.user_id
      where m.club_id = c.id), '[]'::jsonb),
    'invites', coalesce((select jsonb_agg(jsonb_build_object(
      'id', i.id, 'club_id', i.club_id, 'club_name', c.name, 'created_at', i.created_at
    )) from public.club_invites i where i.club_id = c.id
      and i.invited_user_id = auth.uid() and i.status = 'pending'), '[]'::jsonb)
  ) into result
  from public.clubs c where c.id = target_club_id;

  return result;
end;
$$;

revoke all on function public.get_lockin_club_detail(uuid) from public, anon;
grant execute on function public.get_lockin_club_detail(uuid) to authenticated;

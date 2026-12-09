-- Let members leave clubs and let leaders remove clubs they manage.

create or replace function public.leave_lockin_club(target_club_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  current_member uuid := auth.uid();
  current_role text;
  next_leader uuid;
begin
  if current_member is null then raise exception 'Sign in required'; end if;
  perform 1 from public.clubs where id = target_club_id for update;
  if not found then raise exception 'Club not found'; end if;
  select role into current_role from public.club_members
    where club_id = target_club_id and user_id = current_member for update;
  if not found then raise exception 'Club membership required'; end if;

  if current_role = 'leader' then
    select user_id into next_leader from public.club_members
      where club_id = target_club_id and user_id <> current_member
      order by joined_at, user_id limit 1 for update;
    if next_leader is null then
      delete from public.clubs where id = target_club_id;
    else
      update public.club_members set role = 'member'
        where club_id = target_club_id and role = 'leader';
      update public.club_members set role = 'leader'
        where club_id = target_club_id and user_id = next_leader;
      update public.clubs set owner_id = next_leader where id = target_club_id;
    end if;
  end if;

  delete from public.club_members where club_id = target_club_id and user_id = current_member;
  update public.profiles set featured_club_id = null
    where id = current_member and featured_club_id = target_club_id;
  return true;
end;
$$;

create or replace function public.delete_lockin_club(target_club_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare current_member uuid := auth.uid();
begin
  if current_member is null then raise exception 'Sign in required'; end if;
  perform 1 from public.clubs where id = target_club_id for update;
  if not found then raise exception 'Club not found'; end if;
  perform 1 from public.club_members
    where club_id = target_club_id and user_id = current_member and role = 'leader' for update;
  if not found then raise exception 'Club leader permission required'; end if;
  update public.profiles set featured_club_id = null where featured_club_id = target_club_id;
  delete from public.clubs where id = target_club_id;
  return true;
end;
$$;

revoke all on function public.leave_lockin_club(uuid) from public, anon;
revoke all on function public.delete_lockin_club(uuid) from public, anon;
grant execute on function public.leave_lockin_club(uuid) to authenticated;
grant execute on function public.delete_lockin_club(uuid) to authenticated;

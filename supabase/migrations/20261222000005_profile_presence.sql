-- Expose last-seen timestamps to the signed-in user and accepted friends only.
create or replace function public.get_lockin_profile_presence(target_user_ids uuid[])
returns table(user_id uuid, last_seen_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.last_seen_at
  from public.profiles p
  where auth.uid() is not null
    and p.id = any(coalesce(target_user_ids, '{}'::uuid[]))
    and (
      p.id = auth.uid()
      or exists (
        select 1
        from public.friendships f
        where f.status = 'accepted'
          and (
            (f.requester_id = auth.uid() and f.addressee_id = p.id)
            or (f.addressee_id = auth.uid() and f.requester_id = p.id)
          )
      )
    );
$$;

revoke all on function public.get_lockin_profile_presence(uuid[]) from public, anon;
grant execute on function public.get_lockin_profile_presence(uuid[]) to authenticated;

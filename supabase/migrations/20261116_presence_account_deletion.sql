-- Friend-only Realtime Presence, with one private channel per member.
-- Existing projects: run after 20261115_language_partners_xp.sql.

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

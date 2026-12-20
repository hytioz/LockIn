-- Allow owners to update only the private session metadata used by the app.
grant update (pauses, pause_duration) on public.shared_sessions to authenticated;
drop policy if exists "Owners update shared session metadata" on public.shared_sessions;
create policy "Owners update shared session metadata"
  on public.shared_sessions for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- Enforce the proof requirement in the RPC as well as in the share dialog.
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
    select 1 from public.shared_sessions s
    where s.user_id = current_user_id and s.session_key = session_id and s.proof_type is not null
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
  insert into public.shared_sessions (
    user_id, session_key, started_at, title, duration, category, rating,
    tagged_friend_id, tagged_friend_ids, description
  ) values (
    current_user_id, session_id, start_time,
    left(coalesce(nullif(session_data ->> 'title', ''), 'Focus session'), 120), duration_seconds,
    left(coalesce(nullif(session_data ->> 'category', ''), 'Deep work'), 40),
    case when session_data ->> 'rating' ~ '^[1-5]$' then (session_data ->> 'rating')::integer else null end,
    partner_ids[1], partner_ids, session_description
  ) on conflict (user_id, session_key) do update set
    started_at = excluded.started_at, title = excluded.title, duration = excluded.duration,
    category = excluded.category, rating = excluded.rating, tagged_friend_id = excluded.tagged_friend_id,
    tagged_friend_ids = excluded.tagged_friend_ids, description = excluded.description
  returning id into share_id;
  return share_id;
end;
$$;
revoke all on function public.share_lockin_session(text, uuid[]) from public, anon;
grant execute on function public.share_lockin_session(text, uuid[]) to authenticated;

-- Private Realtime topics expose document edits only to document participants.
create or replace function public.lockin_document_can_read(target_document uuid)
returns boolean language sql stable security definer set search_path = '' set row_security = off as $$
  select public.lockin_document_is_owner(target_document)
    or exists(select 1 from public.lockin_document_shares s where s.document_id=target_document and s.user_id=(select auth.uid()));
$$;
revoke all on function public.lockin_document_can_read(uuid) from public;
grant execute on function public.lockin_document_can_read(uuid) to authenticated;
drop policy if exists "Lock In document collaborators can receive realtime edits" on realtime.messages;
create policy "Lock In document collaborators can receive realtime edits"
  on realtime.messages for select to authenticated
  using (
    realtime.topic() ~* '^lockin-document:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    and public.lockin_document_can_read(substring(realtime.topic() from 17)::uuid)
  );
drop policy if exists "Lock In document editors can broadcast edits" on realtime.messages;
create policy "Lock In document editors can broadcast edits"
  on realtime.messages for insert to authenticated
  with check (
    extension = 'broadcast'
    and realtime.topic() ~* '^lockin-document:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    and public.lockin_document_can_edit(substring(realtime.topic() from 17)::uuid)
  );

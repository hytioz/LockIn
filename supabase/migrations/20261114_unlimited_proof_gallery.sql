-- Remove the five-photo proof cap for existing projects. Run after 20261113_public_evidence_lifetime_activity.sql.

alter table public.shared_sessions drop constraint if exists shared_sessions_proof_image_paths_check;
alter table public.shared_sessions add constraint shared_sessions_proof_image_paths_check
  check (jsonb_typeof(proof_image_paths) = 'array');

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
    if cardinality(private_paths) < 1 then
      raise exception 'Written proof needs at least one photo';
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

revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from public;
revoke all on function public.set_lockin_shared_session_proof(text, boolean, text[]) from anon;
grant execute on function public.set_lockin_shared_session_proof(text, boolean, text[]) to authenticated;

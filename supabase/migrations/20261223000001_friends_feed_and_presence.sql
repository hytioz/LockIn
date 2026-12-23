-- Keep friend lookups scoped to the signed-in user's relationships so the
-- feed and presence UI do not wait on a full scan of every account's sessions.
drop function if exists public.get_lockin_friends();
create function public.get_lockin_friends()
returns table (
  relationship_id uuid, member_id uuid, display_name text, bio text,
  avatar_url text, level integer, frame_tier integer, total_seconds bigint,
  status text, direction text, last_seen_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with relations as (
    select f.id, f.created_at, f.status,
      case when f.requester_id = auth.uid() then f.addressee_id else f.requester_id end as other_id,
      case when f.requester_id = auth.uid() then 'outgoing' else 'incoming' end as direction
    from public.friendships f
    where auth.uid() in (f.requester_id, f.addressee_id)
  )
  select r.id, p.id, p.display_name, p.bio, p.avatar_url, p.level, p.frame_tier,
    coalesce(totals.seconds, 0)::bigint, r.status, r.direction,
    case when r.status = 'accepted' then p.last_seen_at else null end
  from relations r
  join public.profiles p on p.id = r.other_id
  left join public.user_data d on d.user_id = p.id
  left join lateral (
    select coalesce(sum(case
      when session_row.value ->> 'duration' ~ '^[0-9]{1,12}$'
        then (session_row.value ->> 'duration')::bigint
      else 0
    end), 0)::bigint as seconds
    from jsonb_array_elements(case
      when jsonb_typeof(d.payload -> 'sessions') = 'array' then d.payload -> 'sessions'
      else '[]'::jsonb
    end) session_row(value)
  ) totals on true
  order by (r.status = 'accepted') desc, r.created_at desc;
$$;
revoke all on function public.get_lockin_friends() from public, anon;
grant execute on function public.get_lockin_friends() to authenticated;

-- Return recent activity from this account's accepted friends only. The old
-- global top-50 list could be filled by unrelated accounts before the client
-- had a chance to filter it.
create index if not exists shared_sessions_owner_created_at_idx
  on public.shared_sessions (user_id, created_at desc);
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
    from jsonb_array_elements(case
      when jsonb_typeof(ud.payload -> 'sessions') = 'array' then ud.payload -> 'sessions'
      else '[]'::jsonb
    end) session_row(value)
    join jsonb_array_elements(case
      when jsonb_typeof(ud.payload -> 'projects') = 'array' then ud.payload -> 'projects'
      else '[]'::jsonb
    end) project_row(value) on project_row.value ->> 'id' = session_row.value ->> 'projectId'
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
    and (s.user_id = auth.uid() or exists (
      select 1 from public.friendships f
      where f.status = 'accepted'
        and ((f.requester_id = auth.uid() and f.addressee_id = s.user_id)
          or (f.addressee_id = auth.uid() and f.requester_id = s.user_id))
    ))
  order by s.created_at desc
  limit 100;
$$;
revoke all on function public.get_lockin_social_feed() from public, anon;
grant execute on function public.get_lockin_social_feed() to authenticated;

-- Make private presence subscriptions explicit and friend-only. This is safe
-- to reapply for projects that already ran the earlier presence migration.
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

drop policy if exists "Lock In members can read presence" on realtime.messages;
create policy "Lock In members can read presence"
  on realtime.messages for select to authenticated
  using (
    extension = 'presence'
    and (
      (select public.lockin_presence_target_id()) = (select auth.uid())
      or exists (
        select 1 from public.friendships f
        where f.status = 'accepted'
          and ((f.requester_id = (select auth.uid()) and f.addressee_id = (select public.lockin_presence_target_id()))
            or (f.addressee_id = (select auth.uid()) and f.requester_id = (select public.lockin_presence_target_id())))
      )
    )
  );

drop policy if exists "Lock In members can publish presence" on realtime.messages;
create policy "Lock In members can publish presence"
  on realtime.messages for insert to authenticated
  with check (
    extension = 'presence'
    and (select public.lockin_presence_target_id()) = (select auth.uid())
  );

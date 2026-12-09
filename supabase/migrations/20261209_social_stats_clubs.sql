-- Social stats comparisons, profile highlights, and member-only clubs.

alter table public.profiles
  add column if not exists pinned_session_key text,
  add column if not exists featured_club_id uuid;

create table if not exists public.clubs (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 2 and 40),
  description text not null default '' check (char_length(description) <= 240),
  photo_url text,
  owner_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.club_members (
  club_id uuid not null references public.clubs(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'member' check (role in ('leader','member')),
  joined_at timestamptz not null default now(),
  primary key (club_id, user_id)
);

create table if not exists public.club_invites (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.clubs(id) on delete cascade,
  invited_by uuid not null references auth.users(id) on delete cascade,
  invited_user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  unique (club_id, invited_user_id)
);

create table if not exists public.club_messages (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.clubs(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists club_messages_feed_idx on public.club_messages(club_id, created_at desc);
create index if not exists club_members_user_idx on public.club_members(user_id, club_id);

alter table public.clubs enable row level security;
alter table public.club_members enable row level security;
alter table public.club_invites enable row level security;
alter table public.club_messages enable row level security;
revoke all on public.clubs, public.club_members, public.club_invites, public.club_messages from anon, authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-club-photos', 'lockin-club-photos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 5242880;
drop policy if exists "Club photos are public" on storage.objects;
create policy "Club photos are public" on storage.objects for select to public
  using (bucket_id = 'lockin-club-photos');
drop policy if exists "Members upload their club photos" on storage.objects;
create policy "Members upload their club photos" on storage.objects for insert to authenticated
  with check (bucket_id = 'lockin-club-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Members update their club photos" on storage.objects;
create policy "Members update their club photos" on storage.objects for update to authenticated
  using (bucket_id = 'lockin-club-photos' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'lockin-club-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Members delete their club photos" on storage.objects;
create policy "Members delete their club photos" on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-club-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);

create or replace function public.lockin_week_seconds(member_id uuid)
returns bigint language sql stable security definer set search_path = '' as $$
  select coalesce(sum(case when e.value ->> 'duration' ~ '^[0-9]{1,10}$'
    then (e.value ->> 'duration')::bigint else 0 end), 0)::bigint
  from public.user_data d
  cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
    then d.payload -> 'sessions' else '[]'::jsonb end) e(value)
  where d.user_id = member_id
    and (case
      when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
      when e.value ->> 'startedAt' ~ '^[0-9]{1,15}$' then to_timestamp(((e.value ->> 'startedAt')::numeric / 1000)::double precision)::date
      else null end) >= date_trunc('week', current_date)::date
    and (case
      when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
      when e.value ->> 'startedAt' ~ '^[0-9]{1,15}$' then to_timestamp(((e.value ->> 'startedAt')::numeric / 1000)::double precision)::date
      else null end) < (date_trunc('week', current_date)::date + 7);
$$;

create or replace function public.get_lockin_friend_comparison(target_id uuid, period_days integer default 7)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  current_id uuid := auth.uid();
  days_back integer := greatest(7, least(36500, coalesce(period_days, 7)));
  payload jsonb;
begin
  if current_id is null then raise exception 'Sign in required'; end if;
  if not exists (select 1 from public.friendships f where f.status = 'accepted'
    and ((f.requester_id = current_id and f.addressee_id = target_id)
      or (f.requester_id = target_id and f.addressee_id = current_id))) then
    raise exception 'Friend connection required';
  end if;
  with members(member_id, label) as (values (current_id, 'self'), (target_id, 'friend')),
  sessions as (
    select m.label,
      case when e.value ->> 'duration' ~ '^[0-9]{1,10}$' then (e.value ->> 'duration')::bigint else 0 end seconds,
      case
        when e.value ->> 'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e.value ->> 'date')::date
        when e.value ->> 'startedAt' ~ '^[0-9]{1,15}$' then to_timestamp(((e.value ->> 'startedAt')::numeric / 1000)::double precision)::date
        when e.value ->> 'endedAt' ~ '^[0-9]{1,15}$' then to_timestamp(((e.value ->> 'endedAt')::numeric / 1000)::double precision)::date
        else null end work_date
    from members m left join public.user_data d on d.user_id = m.member_id
    left join lateral jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
      then d.payload -> 'sessions' else '[]'::jsonb end) e(value) on true
  ), summary as (
    select label, coalesce(sum(seconds) filter (where work_date >= current_date - days_back + 1 and work_date <= current_date),0)::bigint seconds,
      count(*) filter (where work_date >= current_date - days_back + 1 and work_date <= current_date and seconds > 0)::integer session_count,
      count(distinct work_date) filter (where work_date >= current_date - days_back + 1 and work_date <= current_date and seconds > 0)::integer active_days,
      coalesce(avg(seconds) filter (where work_date >= current_date - days_back + 1 and work_date <= current_date and seconds > 0),0)::bigint average_session
    from sessions group by label
  )
  select jsonb_build_object('period_days', days_back,
    'self', coalesce((select to_jsonb(s) from summary s where label='self'), '{}'::jsonb),
    'friend', coalesce((select to_jsonb(s) from summary s where label='friend'), '{}'::jsonb)) into payload;
  return payload;
end;
$$;

create or replace function public.create_lockin_club(club_name text, club_description text default '', club_photo_url text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  insert into public.clubs(name, description, photo_url, owner_id)
    values (btrim(club_name), left(coalesce(club_description,''),240), nullif(club_photo_url,''), auth.uid()) returning id into new_id;
  insert into public.club_members(club_id,user_id,role) values (new_id,auth.uid(),'leader');
  return new_id;
end;
$$;

create or replace function public.get_lockin_clubs()
returns table(id uuid,name text,description text,photo_url text,owner_id uuid,role text,member_count bigint,weekly_seconds bigint,joined_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.id,c.name,c.description,c.photo_url,c.owner_id,m.role,
    (select count(*) from public.club_members cm where cm.club_id=c.id),
    coalesce((select sum(public.lockin_week_seconds(cm.user_id)) from public.club_members cm where cm.club_id=c.id),0),m.joined_at
  from public.club_members m join public.clubs c on c.id=m.club_id
  where auth.uid()=m.user_id order by c.created_at desc;
$$;

create or replace function public.get_lockin_club_ranking()
returns table(id uuid,name text,description text,photo_url text,owner_id uuid,member_count bigint,weekly_seconds bigint)
language sql stable security definer set search_path = '' as $$
  select c.id,c.name,c.description,c.photo_url,c.owner_id,
    (select count(*) from public.club_members cm where cm.club_id=c.id),
    coalesce((select sum(public.lockin_week_seconds(cm.user_id)) from public.club_members cm where cm.club_id=c.id),0)
  from public.clubs c order by 7 desc,c.name limit 50;
$$;

create or replace function public.get_lockin_club_detail(target_club_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if auth.uid() is null or not exists(select 1 from public.club_members where club_id=target_club_id and user_id=auth.uid()) then raise exception 'Club membership required'; end if;
  select jsonb_build_object('club',to_jsonb(c),'members',coalesce((select jsonb_agg(jsonb_build_object(
    'user_id',p.id,'display_name',p.display_name,'avatar_url',p.avatar_url,'role',m.role,'joined_at',m.joined_at)
    order by case when m.role='leader' then 0 else 1 end,p.display_name) from public.club_members m join public.profiles p on p.id=m.user_id where m.club_id=c.id),'[]'::jsonb),
    'invites',coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'club_id',i.club_id,'club_name',c.name,'created_at',i.created_at)) from public.club_invites i where i.club_id=c.id and i.invited_user_id=auth.uid() and i.status='pending'),'[]'::jsonb))
  into result from public.clubs c where c.id=target_club_id;
  return result;
end;
$$;

create or replace function public.invite_lockin_club_member(target_club_id uuid, target_member_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare invite_id uuid;
begin
  if auth.uid() is null or not exists(select 1 from public.club_members where club_id=target_club_id and user_id=auth.uid() and role='leader') then raise exception 'Club leader permission required'; end if;
  if not exists(select 1 from public.friendships f where f.status='accepted' and ((f.requester_id=auth.uid() and f.addressee_id=target_member_id) or (f.requester_id=target_member_id and f.addressee_id=auth.uid()))) then raise exception 'Invite friends only'; end if;
  insert into public.club_invites(club_id,invited_by,invited_user_id) values(target_club_id,auth.uid(),target_member_id)
    on conflict(club_id,invited_user_id) do update set invited_by=excluded.invited_by,status='pending',created_at=now() returning id into invite_id;
  return invite_id;
end;
$$;

create or replace function public.respond_lockin_club_invite(invite_id uuid, accept_invite boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
declare invite_row public.club_invites%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into invite_row from public.club_invites where id=invite_id and invited_user_id=auth.uid() and status='pending' for update;
  if not found then return false; end if;
  update public.club_invites set status=case when accept_invite then 'accepted' else 'declined' end where id=invite_row.id;
  if accept_invite then insert into public.club_members(club_id,user_id,role) values(invite_row.club_id,auth.uid(),'member') on conflict do nothing; end if;
  return true;
end;
$$;

create or replace function public.get_lockin_club_invites()
returns table(id uuid,club_id uuid,club_name text,club_photo_url text,invited_by_name text,created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select i.id,i.club_id,c.name,c.photo_url,p.display_name,i.created_at
  from public.club_invites i join public.clubs c on c.id=i.club_id
  join public.profiles p on p.id=i.invited_by
  where auth.uid() is not null and i.invited_user_id=auth.uid() and i.status='pending'
  order by i.created_at desc;
$$;

create or replace function public.get_lockin_club_messages(target_club_id uuid)
returns table(id uuid,user_id uuid,display_name text,avatar_url text,body text,created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select m.id,m.user_id,p.display_name,p.avatar_url,m.body,m.created_at
  from public.club_messages m join public.profiles p on p.id=m.user_id
  where m.club_id=target_club_id and auth.uid() is not null
    and exists(select 1 from public.club_members cm where cm.club_id=m.club_id and cm.user_id=auth.uid())
  order by m.created_at desc limit 100;
$$;

create or replace function public.send_lockin_club_message(target_club_id uuid, message_body text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare message_id uuid;
begin
  if auth.uid() is null or not exists(select 1 from public.club_members where club_id=target_club_id and user_id=auth.uid()) then raise exception 'Club membership required'; end if;
  insert into public.club_messages(club_id,user_id,body) values(target_club_id,auth.uid(),btrim(message_body)) returning id into message_id;
  return message_id;
end;
$$;

create or replace function public.set_lockin_profile_features(pinned_key text default null, featured_club uuid default null)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if pinned_key is not null and not exists(select 1 from public.shared_sessions where user_id=auth.uid() and session_key=pinned_key) then raise exception 'Share this session before pinning it'; end if;
  if featured_club is not null and not exists(select 1 from public.club_members cm where cm.club_id=featured_club and cm.user_id=auth.uid()) then raise exception 'Join the club before featuring it'; end if;
  update public.profiles set pinned_session_key=pinned_key,featured_club_id=featured_club where id=auth.uid();
  return found;
end;
$$;

create or replace function public.get_lockin_profile_extras(target_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when auth.uid() is null then '{}'::jsonb else jsonb_build_object(
    'pinned_session_key',p.pinned_session_key,'featured_club_id',p.featured_club_id,
    'featured_club_name',c.name,'featured_club_photo_url',c.photo_url)
  end from public.profiles p left join public.clubs c on c.id=p.featured_club_id where p.id=target_id;
$$;

revoke all on function public.lockin_week_seconds(uuid) from public, anon, authenticated;
revoke all on function public.get_lockin_friend_comparison(uuid,integer) from public, anon;
revoke all on function public.create_lockin_club(text,text,text) from public, anon;
revoke all on function public.get_lockin_clubs() from public, anon;
revoke all on function public.get_lockin_club_ranking() from public, anon;
revoke all on function public.get_lockin_club_detail(uuid) from public, anon;
revoke all on function public.invite_lockin_club_member(uuid,uuid) from public, anon;
revoke all on function public.respond_lockin_club_invite(uuid,boolean) from public, anon;
revoke all on function public.get_lockin_club_invites() from public, anon;
revoke all on function public.get_lockin_club_messages(uuid) from public, anon;
revoke all on function public.send_lockin_club_message(uuid,text) from public, anon;
revoke all on function public.set_lockin_profile_features(text,uuid) from public, anon;
revoke all on function public.get_lockin_profile_extras(uuid) from public, anon;
grant execute on function public.get_lockin_friend_comparison(uuid,integer) to authenticated;
grant execute on function public.create_lockin_club(text,text,text) to authenticated;
grant execute on function public.get_lockin_clubs() to authenticated;
grant execute on function public.get_lockin_club_ranking() to authenticated;
grant execute on function public.get_lockin_club_detail(uuid) to authenticated;
grant execute on function public.invite_lockin_club_member(uuid,uuid) to authenticated;
grant execute on function public.respond_lockin_club_invite(uuid,boolean) to authenticated;
grant execute on function public.get_lockin_club_invites() to authenticated;
grant execute on function public.get_lockin_club_messages(uuid) to authenticated;
grant execute on function public.send_lockin_club_message(uuid,text) to authenticated;
grant execute on function public.set_lockin_profile_features(text,uuid) to authenticated;
grant execute on function public.get_lockin_profile_extras(uuid) to authenticated;

-- Run once on existing projects that applied the earlier schema without bio, level, or avatar_url.

alter table public.profiles
  add column if not exists bio text not null default '',
  add column if not exists level integer not null default 1,
  add column if not exists avatar_url text;

alter table public.profiles
  drop constraint if exists profiles_bio_max_length;
alter table public.profiles
  add constraint profiles_bio_max_length check (char_length(bio) <= 10);
alter table public.profiles
  drop constraint if exists profiles_level_positive;
alter table public.profiles
  add constraint profiles_level_positive check (level >= 1);

grant select, insert, update on public.profiles to authenticated;
drop policy if exists "Users read their own profile" on public.profiles;
create policy "Users read their own profile"
  on public.profiles for select to authenticated
  using ((select auth.uid()) = id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-avatars', 'Lock In avatars', true, 524288, array['image/jpeg'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Lock In avatar owners can read objects" on storage.objects;
create policy "Lock In avatar owners can read objects"
  on storage.objects for select to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text));
drop policy if exists "Lock In avatar owners can upload objects" on storage.objects;
create policy "Lock In avatar owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-avatars'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In avatar owners can update objects" on storage.objects;
create policy "Lock In avatar owners can update objects"
  on storage.objects for update to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text))
  with check (
    bucket_id = 'lockin-avatars'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In avatar owners can delete objects" on storage.objects;
create policy "Lock In avatar owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-avatars' and owner_id = (select auth.uid()::text));

create or replace function public.lockin_level_for_xp(total_xp bigint)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  current_level integer := 1;
  xp_to_next bigint := 500;
  remaining_xp bigint := greatest(coalesce(total_xp, 0), 0);
begin
  while remaining_xp >= xp_to_next loop
    remaining_xp := remaining_xp - xp_to_next;
    current_level := current_level + 1;
    xp_to_next := 500 + (current_level - 1) * 125;
  end loop;
  return current_level;
end;
$$;

revoke all on function public.lockin_level_for_xp(bigint) from public;

with profile_xp as (
  select
    p.id,
    coalesce(d.payload #>> '{profile,bio}', '') as bio,
    coalesce((
      select sum(case when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
        then (item.value ->> 'xp')::bigint else 0 end)
      from jsonb_array_elements(
        case when jsonb_typeof(d.payload -> 'sessions') = 'array'
          then d.payload -> 'sessions' else '[]'::jsonb end
      ) as item(value)
    ), 0)
    + coalesce((
      select sum(case when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
        then case when item.value ->> 'rewarded' = 'true' then 0 else (item.value ->> 'xp')::bigint end else 0 end)
      from jsonb_each(
        case when jsonb_typeof(d.payload -> 'unlocked') = 'object'
          then d.payload -> 'unlocked' else '{}'::jsonb end
      ) as item(key, value)
    ), 0)
    + coalesce((
      select sum(case when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
        then (item.value ->> 'xp')::bigint else 0 end)
      from jsonb_each(
        case when jsonb_typeof(d.payload -> 'claimedQuests') = 'object'
          then d.payload -> 'claimedQuests' else '{}'::jsonb end
      ) as item(key, value)
    ), 0) as total_xp
  from public.profiles as p
  left join public.user_data as d on d.user_id = p.id
)
update public.profiles as p
set bio = left(profile_xp.bio, 10),
    level = public.lockin_level_for_xp(profile_xp.total_xp::bigint)
from profile_xp
where p.id = profile_xp.id;

drop function if exists public.get_leaderboard();
create function public.get_leaderboard()
returns table (
  rank bigint,
  display_name text,
  total_seconds bigint,
  is_me boolean,
  level integer,
  bio text,
  avatar_url text
)
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select
      p.id,
      p.display_name,
      p.level,
      p.bio,
      p.avatar_url,
      coalesce(sum(
        case
          when entry.value ->> 'duration' ~ '^[0-9]{1,12}$'
            then (entry.value ->> 'duration')::bigint
          else 0
        end
      ), 0)::bigint as seconds
    from public.profiles as p
    left join public.user_data as d on d.user_id = p.id
    left join lateral jsonb_array_elements(
      case
        when jsonb_typeof(d.payload -> 'sessions') = 'array'
          then d.payload -> 'sessions'
        else '[]'::jsonb
      end
    ) as entry(value) on true
    group by p.id, p.display_name, p.level, p.bio, p.avatar_url
  ), ranked as (
    select
      row_number() over (order by totals.seconds desc, totals.display_name asc) as position,
      totals.id,
      totals.display_name,
      totals.seconds,
      totals.level,
      totals.bio,
      totals.avatar_url
    from totals
  )
  select
    ranked.position,
    ranked.display_name,
    ranked.seconds,
    ranked.id = (select auth.uid()),
    ranked.level,
    ranked.bio,
    ranked.avatar_url
  from ranked
  order by ranked.position;
$$;

revoke all on function public.get_leaderboard() from public;
grant execute on function public.get_leaderboard() to anon, authenticated;

-- Level frames every five levels, private session evidence, live friend notices,
-- and collectible meme reactions for shared sessions.
-- Run after 20261111_public_progress_cosmetics.sql on an existing project.

alter table public.profiles
  drop constraint if exists profiles_frame_tier_range;
alter table public.profiles
  add constraint profiles_frame_tier_range
  check (frame_tier is null or frame_tier between 0 and 20);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-session-evidence', 'Lock In session evidence', false, 1048576, array['image/jpeg'])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Lock In evidence owners can read objects" on storage.objects;
create policy "Lock In evidence owners can read objects"
  on storage.objects for select to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text));
drop policy if exists "Lock In evidence owners can upload objects" on storage.objects;
create policy "Lock In evidence owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-session-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In evidence owners can update objects" on storage.objects;
create policy "Lock In evidence owners can update objects"
  on storage.objects for update to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text))
  with check (
    bucket_id = 'lockin-session-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );
drop policy if exists "Lock In evidence owners can delete objects" on storage.objects;
create policy "Lock In evidence owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-session-evidence' and owner_id = (select auth.uid()::text));

create table if not exists public.shared_session_reactions (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.shared_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  meme_id text not null check (meme_id in (
    'brain-mode', 'study-gremlin', 'academic-weapon', 'deadline-frog',
    'touch-grass', 'library-ghost', 'sleepy-owl', 'final-boss'
  )),
  created_at timestamptz not null default now(),
  constraint shared_session_reactions_unique unique (session_id, user_id, meme_id)
);

create index if not exists shared_session_reactions_session_idx
  on public.shared_session_reactions (session_id);
alter table public.shared_session_reactions enable row level security;
revoke all on public.shared_session_reactions from anon, authenticated;
grant select, insert, delete on public.shared_session_reactions to authenticated;
drop policy if exists "Members read shared session reactions" on public.shared_session_reactions;
create policy "Members read shared session reactions"
  on public.shared_session_reactions for select to authenticated using (true);
drop policy if exists "Members add own shared session reactions" on public.shared_session_reactions;
create policy "Members add own shared session reactions"
  on public.shared_session_reactions for insert to authenticated
  with check ((select auth.uid()) = user_id);
drop policy if exists "Members remove own shared session reactions" on public.shared_session_reactions;
create policy "Members remove own shared session reactions"
  on public.shared_session_reactions for delete to authenticated
  using ((select auth.uid()) = user_id);

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'friendships'
    ) then
      alter publication supabase_realtime add table public.friendships;
    end if;
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public'
        and tablename = 'shared_session_reactions'
    ) then
      alter publication supabase_realtime add table public.shared_session_reactions;
    end if;
  end if;
end;
$$;

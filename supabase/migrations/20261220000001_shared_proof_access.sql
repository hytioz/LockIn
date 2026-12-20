-- Shared proof images can be opened by anyone with the shared session URL.
-- Uploads and deletes remain owner-only.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('lockin-shared-evidence', 'Lock In shared session evidence', true, 1048576, array['image/jpeg'])
on conflict (id) do update set
  public = true,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Lock In shared evidence is publicly readable" on storage.objects;
create policy "Lock In shared evidence is publicly readable"
  on storage.objects for select to public
  using (bucket_id = 'lockin-shared-evidence');

drop policy if exists "Lock In shared evidence owners can upload objects" on storage.objects;
create policy "Lock In shared evidence owners can upload objects"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'lockin-shared-evidence'
    and (storage.foldername(name))[1] = (select auth.uid()::text)
  );

drop policy if exists "Lock In shared evidence owners can delete objects" on storage.objects;
create policy "Lock In shared evidence owners can delete objects"
  on storage.objects for delete to authenticated
  using (bucket_id = 'lockin-shared-evidence' and owner_id = (select auth.uid()::text));

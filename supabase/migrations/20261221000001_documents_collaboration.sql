create table if not exists public.lockin_documents (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  title text not null default 'Untitled' check (char_length(title) <= 200),
  content text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.lockin_document_shares (
  document_id uuid not null references public.lockin_documents(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  permission text not null check (permission in ('read','edit')),
  granted_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(document_id,user_id)
);
alter table public.lockin_documents enable row level security;
alter table public.lockin_document_shares enable row level security;
drop policy if exists "documents_read_owner_or_shared" on public.lockin_documents;
create policy "documents_read_owner_or_shared" on public.lockin_documents for select to authenticated using (owner_id = (select auth.uid()) or exists (select 1 from public.lockin_document_shares s where s.document_id=id and s.user_id=(select auth.uid())));
drop policy if exists "documents_insert_owner" on public.lockin_documents;
create policy "documents_insert_owner" on public.lockin_documents for insert to authenticated with check (owner_id=(select auth.uid()));
drop policy if exists "documents_update_owner_or_editor" on public.lockin_documents;
create policy "documents_update_owner_or_editor" on public.lockin_documents for update to authenticated using (owner_id=(select auth.uid()) or exists(select 1 from public.lockin_document_shares s where s.document_id=id and s.user_id=(select auth.uid()) and s.permission='edit')) with check (owner_id=(select auth.uid()) or exists(select 1 from public.lockin_document_shares s where s.document_id=id and s.user_id=(select auth.uid()) and s.permission='edit'));
drop policy if exists "documents_delete_owner" on public.lockin_documents;
create policy "documents_delete_owner" on public.lockin_documents for delete to authenticated using (owner_id=(select auth.uid()));
drop policy if exists "document_shares_read_participants" on public.lockin_document_shares;
create policy "document_shares_read_participants" on public.lockin_document_shares for select to authenticated using (user_id=(select auth.uid()) or exists(select 1 from public.lockin_documents d where d.id=document_id and d.owner_id=(select auth.uid())));
drop policy if exists "document_shares_owner_manage" on public.lockin_document_shares;
create policy "document_shares_owner_manage" on public.lockin_document_shares for all to authenticated using (exists(select 1 from public.lockin_documents d where d.id=document_id and d.owner_id=(select auth.uid()))) with check (granted_by=(select auth.uid()) and exists(select 1 from public.lockin_documents d where d.id=document_id and d.owner_id=(select auth.uid())));
create index if not exists lockin_documents_owner_updated_idx on public.lockin_documents(owner_id,updated_at desc);
create index if not exists lockin_document_shares_user_idx on public.lockin_document_shares(user_id);
grant select,insert,update,delete on public.lockin_documents to authenticated;
grant select,insert,update,delete on public.lockin_document_shares to authenticated;
-- Enable realtime document synchronization and membership changes.
do $$
begin
  if exists (select 1 from pg_publication where pubname='supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='lockin_documents') then
      alter publication supabase_realtime add table public.lockin_documents;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='lockin_document_shares') then
      alter publication supabase_realtime add table public.lockin_document_shares;
    end if;
  end if;
end $$;
-- Replace cross-table RLS checks with SECURITY DEFINER helpers to avoid recursive RLS evaluation.
create or replace function public.lockin_document_is_owner(target_document uuid)
returns boolean language sql stable security definer set search_path = '' set row_security = off as $$
  select exists(select 1 from public.lockin_documents d where d.id=target_document and d.owner_id=(select auth.uid()));
$$;
create or replace function public.lockin_document_can_edit(target_document uuid)
returns boolean language sql stable security definer set search_path = '' set row_security = off as $$
  select public.lockin_document_is_owner(target_document) or exists(select 1 from public.lockin_document_shares s where s.document_id=target_document and s.user_id=(select auth.uid()) and s.permission='edit');
$$;
revoke all on function public.lockin_document_is_owner(uuid) from public;
revoke all on function public.lockin_document_can_edit(uuid) from public;
grant execute on function public.lockin_document_is_owner(uuid) to authenticated;
grant execute on function public.lockin_document_can_edit(uuid) to authenticated;
drop policy if exists "documents_read_owner_or_shared" on public.lockin_documents;
create policy "documents_read_owner_or_shared" on public.lockin_documents for select to authenticated using (owner_id=(select auth.uid()) or exists(select 1 from public.lockin_document_shares s where s.document_id=id and s.user_id=(select auth.uid())));
drop policy if exists "documents_update_owner_or_editor" on public.lockin_documents;
create policy "documents_update_owner_or_editor" on public.lockin_documents for update to authenticated using (public.lockin_document_can_edit(id)) with check (public.lockin_document_can_edit(id));
drop policy if exists "documents_delete_owner" on public.lockin_documents;
create policy "documents_delete_owner" on public.lockin_documents for delete to authenticated using (public.lockin_document_is_owner(id));
drop policy if exists "document_shares_read_participants" on public.lockin_document_shares;
create policy "document_shares_read_participants" on public.lockin_document_shares for select to authenticated using (user_id=(select auth.uid()) or public.lockin_document_is_owner(document_id));
drop policy if exists "document_shares_owner_manage" on public.lockin_document_shares;
create policy "document_shares_owner_manage" on public.lockin_document_shares for all to authenticated using (public.lockin_document_is_owner(document_id)) with check (granted_by=(select auth.uid()) and public.lockin_document_is_owner(document_id));
-- Harden document RLS: helpers bypass nested policy evaluation without exposing rows.
create or replace function public.lockin_document_is_owner(target_document uuid)
returns boolean language sql stable security definer set search_path = '' set row_security = off as $$
  select exists(select 1 from public.lockin_documents d where d.id=target_document and d.owner_id=(select auth.uid()));
$$;
create or replace function public.lockin_document_can_edit(target_document uuid)
returns boolean language sql stable security definer set search_path = '' set row_security = off as $$
  select public.lockin_document_is_owner(target_document) or exists(select 1 from public.lockin_document_shares s where s.document_id=target_document and s.user_id=(select auth.uid()) and s.permission='edit');
$$;
revoke all on function public.lockin_document_is_owner(uuid) from public;
revoke all on function public.lockin_document_can_edit(uuid) from public;
grant execute on function public.lockin_document_is_owner(uuid) to authenticated;
grant execute on function public.lockin_document_can_edit(uuid) to authenticated;
drop policy if exists "documents_read_owner_or_shared" on public.lockin_documents;
create policy "documents_read_owner_or_shared" on public.lockin_documents for select to authenticated using (owner_id=(select auth.uid()) or exists(select 1 from public.lockin_document_shares s where s.document_id=id and s.user_id=(select auth.uid())));
drop policy if exists "documents_update_owner_or_editor" on public.lockin_documents;
create policy "documents_update_owner_or_editor" on public.lockin_documents for update to authenticated using (public.lockin_document_can_edit(id)) with check (public.lockin_document_can_edit(id));
drop policy if exists "documents_delete_owner" on public.lockin_documents;
create policy "documents_delete_owner" on public.lockin_documents for delete to authenticated using (public.lockin_document_is_owner(id));
drop policy if exists "document_shares_read_participants" on public.lockin_document_shares;
create policy "document_shares_read_participants" on public.lockin_document_shares for select to authenticated using (user_id=(select auth.uid()) or public.lockin_document_is_owner(document_id));
drop policy if exists "document_shares_owner_manage" on public.lockin_document_shares;
create policy "document_shares_owner_manage" on public.lockin_document_shares for all to authenticated using (public.lockin_document_is_owner(document_id)) with check (granted_by=(select auth.uid()) and public.lockin_document_is_owner(document_id));

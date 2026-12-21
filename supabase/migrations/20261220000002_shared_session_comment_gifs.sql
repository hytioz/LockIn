-- Optional image attachments for comments on shared focus sessions.
-- Existing comments remain text-only through the default media_type.

alter table public.shared_session_comments
  add column if not exists media_type text not null default 'text',
  add column if not exists gif_url text,
  add column if not exists gif_preview_url text,
  add column if not exists gif_width integer,
  add column if not exists gif_height integer;

alter table public.shared_session_comments
  drop constraint if exists shared_session_comments_body_check,
  drop constraint if exists shared_session_comments_media_check;

alter table public.shared_session_comments
  add constraint shared_session_comments_media_check check (
    (media_type = 'text'
      and char_length(btrim(body)) between 1 and 500
      and gif_url is null and gif_preview_url is null and gif_width is null and gif_height is null)
    or
    (media_type = 'gif'
      and char_length(btrim(body)) between 0 and 500
      and gif_url is not null
      and (gif_preview_url is null or gif_preview_url ~ '^https://')
      and gif_width is not null
      and gif_height is not null
      and gif_url ~ '^https://'
      and gif_width between 1 and 2048
      and gif_height between 1 and 2048)
  );

-- Changing a function's table return type requires dropping its old signature first.
drop function if exists public.get_lockin_session_comments(uuid[]);
create function public.get_lockin_session_comments(target_session_ids uuid[])
returns table (
  id uuid,
  session_id uuid,
  user_id uuid,
  display_name text,
  avatar_url text,
  level integer,
  frame_tier integer,
  body text,
  created_at timestamptz,
  media_type text,
  gif_url text,
  gif_preview_url text,
  gif_width integer,
  gif_height integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.session_id, c.user_id, p.display_name, p.avatar_url,
    p.level, p.frame_tier, c.body, c.created_at,
    c.media_type, c.gif_url, c.gif_preview_url, c.gif_width, c.gif_height
  from public.shared_session_comments c
  join public.profiles p on p.id = c.user_id
  where auth.uid() is not null
    and c.session_id = any(coalesce(target_session_ids, '{}'::uuid[]))
    and exists (select 1 from public.shared_sessions s where s.id = c.session_id)
  order by c.created_at asc;
$$;
revoke all on function public.get_lockin_session_comments(uuid[]) from public, anon;
grant execute on function public.get_lockin_session_comments(uuid[]) to authenticated;

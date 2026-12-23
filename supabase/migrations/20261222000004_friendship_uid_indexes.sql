-- Friendship endpoints already use immutable auth user UUIDs, never usernames.
-- These indexes keep lookup and username edits independent of friendship storage.
create index if not exists friendships_requester_status_idx
  on public.friendships (requester_id, status);
create index if not exists friendships_addressee_status_idx
  on public.friendships (addressee_id, status);

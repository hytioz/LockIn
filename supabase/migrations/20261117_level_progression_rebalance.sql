-- Historical level-curve migration. Follow with 20261118_linear_level_frames.sql
-- to apply the current fixed 256 XP cost per level and recalculate existing levels.
-- Existing projects: this migration originally ran after 20261116_presence_account_deletion.sql.

create or replace function public.lockin_level_for_xp(total_xp bigint)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  current_level integer := 1;
  xp_to_next bigint := 95;
  remaining_xp bigint := greatest(coalesce(total_xp, 0), 0);
begin
  while current_level < 500 and remaining_xp >= xp_to_next loop
    remaining_xp := remaining_xp - xp_to_next;
    current_level := current_level + 1;
    xp_to_next := 95 + (current_level - 1) / 3;
  end loop;
  return current_level;
end;
$$;

revoke all on function public.lockin_level_for_xp(bigint) from public;

with profile_xp as (
  select
    p.id,
    coalesce((
      select sum(case
        when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
          then (item.value ->> 'xp')::bigint
            + case when item.value ->> 'shareBonusXp' ~ '^[0-9]{1,12}$'
                then (item.value ->> 'shareBonusXp')::bigint else 0 end
        else case when item.value ->> 'shareBonusXp' ~ '^[0-9]{1,12}$'
            then (item.value ->> 'shareBonusXp')::bigint else 0 end
      end)
      from jsonb_array_elements(case when jsonb_typeof(d.payload -> 'sessions') = 'array'
        then d.payload -> 'sessions' else '[]'::jsonb end) as item(value)
    ), 0)
    + coalesce((
      select sum(case
        when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
          then case when item.value ->> 'rewarded' = 'true' then 0 else (item.value ->> 'xp')::bigint end
        else 0
      end)
      from jsonb_each(case when jsonb_typeof(d.payload -> 'unlocked') = 'object'
        then d.payload -> 'unlocked' else '{}'::jsonb end) as item(key, value)
    ), 0)
    + coalesce((
      select sum(case when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
        then (item.value ->> 'xp')::bigint else 0 end)
      from jsonb_each(case when jsonb_typeof(d.payload -> 'claimedQuests') = 'object'
        then d.payload -> 'claimedQuests' else '{}'::jsonb end) as item(key, value)
    ), 0)
    + coalesce((
      select sum(case when item.value ->> 'xp' ~ '^[0-9]{1,12}$'
        then (item.value ->> 'xp')::bigint else 0 end)
      from jsonb_each(case when jsonb_typeof(d.payload -> 'cosmeticsUnlocked') = 'object'
        then d.payload -> 'cosmeticsUnlocked' else '{}'::jsonb end) as item(key, value)
    ), 0) as total_xp
  from public.profiles p
  left join public.user_data d on d.user_id = p.id
)
update public.profiles p
set level = public.lockin_level_for_xp(profile_xp.total_xp::bigint)
from profile_xp
where p.id = profile_xp.id;

alter table public.profiles drop constraint if exists profiles_level_positive;
alter table public.profiles drop constraint if exists profiles_level_range;
alter table public.profiles add constraint profiles_level_range check (level between 1 and 500);

alter table public.profiles drop constraint if exists profiles_frame_tier_range;
alter table public.profiles add constraint profiles_frame_tier_range
  check (frame_tier is null or frame_tier between -1 and 100);
alter table public.profiles alter column frame_tier set default -1;
update public.profiles set frame_tier = -1 where frame_tier is null;

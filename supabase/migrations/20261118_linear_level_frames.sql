-- Equal XP gaps for every level, recalculated against existing member XP.
-- 256 XP per level puts the reported 3,419 XP at level 14 and level 100
-- at 25,344 XP (about 100 hours at the observed account XP/hour rate).
-- Existing projects: run after 20261117_level_progression_rebalance.sql.

create or replace function public.lockin_level_for_xp(total_xp bigint)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
begin
  return least(500::bigint, 1 + greatest(coalesce(total_xp, 0), 0) / 256)::integer;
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

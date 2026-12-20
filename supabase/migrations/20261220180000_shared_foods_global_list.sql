-- Shared foods, v3: one global list of foods every account can draw on.
-- Replaces the pooling of 20261220120000 and 20261220150000.
--
-- The rule (the owner's, 2026-12-20):
--   * A food someone logs that is not on the list yet is added, with the
--     numbers they logged, per unit. The first person to log a food defines
--     it.
--   * Once a food is on the list, its numbers never change. Someone who edits
--     it keeps the edit in their own food memory (user_nutrition_memory,
--     theirs alone); the list is untouched.
--   * Each account's "Remembered" suggestions come from its own logs only
--     (the app's SavedMealService); this list is macros only.
--
-- Additions come from day_logs, through a trigger, so every logged meal from
-- any app version counts and the app calls nothing. The app reads the list
-- with shared_food_numbers(keys): numbers only, for the names it asks for.
-- created_by is kept only so that deleting the account removes what it added
-- (on delete cascade); it is never returned to anyone.
--
-- Never added: foods logged by a teen account (any sign of under 18: the
-- locked guardian-consent birthday, the profile birthday or the profile age);
-- whole meals (a name with "+", ",", "&", "/" or the words "with", "and",
-- "aur", "n"); names that start with an amount ("2 roti"); meal words
-- ("lunch"); impossible numbers (no energy, more than 9.5 kcal per g or ml,
-- 3000+ kcal for one piece or serving, more energy from protein than in
-- total); items the app marked as its offline guess (offlineGuess: true) and
-- the person did not change; more than 300 new foods per account per day.
--
-- public.food_key and the unit rules below are mirrored by the app
-- (SharedFoodService.keyFor and unitKey); keep them in step.

-- ── The list ────────────────────────────────────────────────────────────────
create table if not exists public.shared_foods (
  food_key   text not null check (food_key ~ '^[a-z0-9]{2,80}$'),
  unit       text not null check (char_length(unit) between 1 and 24),
  name       text not null check (char_length(name) between 1 and 120),
  kcal       double precision not null check (kcal > 0 and kcal <= 3000),
  protein    double precision not null check (protein >= 0),
  carbs      double precision check (carbs >= 0),
  fat        double precision check (fat >= 0),
  fiber      double precision check (fiber >= 0),
  created_by uuid references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (food_key, unit)
);

comment on table public.shared_foods is
  'Global food list: per-unit numbers of each single food, set by the first adult account to log it and never changed by later logs or edits. Read only through shared_food_numbers(); written only by the day_logs trigger.';

create index if not exists shared_foods_created_by_idx
  on public.shared_foods (created_by, created_at);

alter table public.shared_foods enable row level security;
revoke all on public.shared_foods from public, anon, authenticated;

-- ── Units, as the app pools them ────────────────────────────────────────────
create or replace function public.food_unit(p_unit text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
           when r in ('g', 'gm', 'gms', 'gram', 'grams',
                      'kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms') then 'g'
           when r in ('ml', 'mls', 'milliliter', 'milliliters', 'millilitre', 'millilitres',
                      'l', 'ltr', 'liter', 'liters', 'litre', 'litres') then 'ml'
           when r in ('pc', 'pcs') then 'piece'
           when length(r) > 3 and right(r, 1) = 's' and right(r, 2) <> 'ss' then left(r, -1)
           else r
         end
    from (select lower(trim(coalesce(nullif(trim(p_unit), ''), 'serving'))) as r) x
$$;

-- How many base units (g or ml) one p_unit is: 1000 for kg and litres.
create or replace function public.food_unit_factor(p_unit text)
returns double precision
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
           when lower(trim(coalesce(p_unit, ''))) in
                ('kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms',
                 'l', 'ltr', 'liter', 'liters', 'litre', 'litres') then 1000.0
           else 1.0
         end::double precision
$$;

-- ── Teen accounts never add to the list ─────────────────────────────────────
create or replace function public.is_teen_account(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
           select 1 from public.guardian_consents g
            where g.user_id = p_user
              and g.child_dob > current_date - interval '18 years')
      or exists (
           select 1 from public.profiles p
            where p.id = p_user
              and (p.age < 18
                   or public.safe_iso_date(p.profile_json->>'dateOfBirth')
                      > current_date - interval '18 years'))
$$;

-- ── Adds the new foods among logged items ───────────────────────────────────
-- p_items: NutritionItem JSON objects as the app stores them in day_logs
-- ({"name", "quantity", "unit", "calories": {"min","max"}, "protein": ...}).
-- Returns how many foods were added. Foods already on the list are left
-- exactly as they are.
create or replace function public.share_foods_from_items(
  p_user uuid,
  p_items jsonb,
  p_daily_cap integer default 300
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_room  integer;
  v_added integer := 0;
begin
  if p_user is null or p_items is null or jsonb_typeof(p_items) <> 'array' then
    return 0;
  end if;
  if public.is_teen_account(p_user) then
    return 0;
  end if;
  select p_daily_cap - count(*)::integer into v_room
    from public.shared_foods
   where created_by = p_user
     and created_at > now() - interval '1 day';
  if v_room <= 0 then
    return 0;
  end if;

  with items as (
    select it ->> 'name' as name,
           public.jsonb_number(it, 'quantity') as qty,
           it ->> 'unit' as raw_unit,
           (public.jsonb_number(it -> 'calories', 'min') + public.jsonb_number(it -> 'calories', 'max')) / 2 as kcal,
           (public.jsonb_number(it -> 'protein', 'min') + public.jsonb_number(it -> 'protein', 'max')) / 2 as protein,
           (public.jsonb_number(it -> 'carbohydrates', 'min') + public.jsonb_number(it -> 'carbohydrates', 'max')) / 2 as carbs,
           (public.jsonb_number(it -> 'fat', 'min') + public.jsonb_number(it -> 'fat', 'max')) / 2 as fat,
           (public.jsonb_number(it -> 'fiber', 'min') + public.jsonb_number(it -> 'fiber', 'max')) / 2 as fiber,
           ord
      from jsonb_array_elements(p_items) with ordinality as e(it, ord)
     where jsonb_typeof(it) = 'object'
       and jsonb_typeof(it -> 'name') = 'string'
       and coalesce(it -> 'offlineGuess', 'false'::jsonb) <> 'true'::jsonb
  ),
  per_unit as (
    select public.food_key(i.name) as k,
           left(trim(i.name), 120) as name,
           public.food_unit(i.raw_unit) as u,
           i.kcal / (i.qty * public.food_unit_factor(i.raw_unit)) as kcal,
           i.protein / (i.qty * public.food_unit_factor(i.raw_unit)) as protein,
           i.carbs / (i.qty * public.food_unit_factor(i.raw_unit)) as carbs,
           i.fat / (i.qty * public.food_unit_factor(i.raw_unit)) as fat,
           i.fiber / (i.qty * public.food_unit_factor(i.raw_unit)) as fiber,
           i.ord
      from items i
     where i.qty > 0
       and i.kcal > 0
       and i.protein is not null
       and i.name !~* '[+,&/]|\m(with|and|aur|n)\M'
       and i.name !~ '^\s*[0-9]'
  ),
  fit as (
    select distinct on (p.k, p.u) p.*
      from per_unit p
     where p.k ~ '^[a-z0-9]{2,80}$'
       and p.k not in ('breakfast', 'lunch', 'dinner', 'snack', 'meal',
                       'food', 'brunch', 'supper', 'total')
       and char_length(p.u) between 1 and 24
       and p.kcal > 0
       and p.kcal <= case when p.u in ('g', 'ml') then 9.5 else 3000 end
       and p.protein >= 0
       and p.protein * 4 <= p.kcal * 1.1 + 1
     order by p.k, p.u, p.ord
  ),
  fresh as (
    select f.*
      from fit f
     where not exists (select 1 from public.shared_foods s where s.food_key = f.k and s.unit = f.u)
     order by f.ord
     limit greatest(v_room, 0)
  )
  insert into public.shared_foods (food_key, unit, name, kcal, protein, carbs, fat, fiber, created_by)
  select k, u, name, kcal, protein, carbs, fat, fiber, p_user
    from fresh
  on conflict (food_key, unit) do nothing;

  get diagnostics v_added = row_count;
  return v_added;
end;
$$;

-- ── Every logged meal offers its foods to the list ──────────────────────────
create or replace function public.share_logged_foods()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  if new.sections_json is null or jsonb_typeof(new.sections_json) <> 'object' then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.sections_json is not distinct from old.sections_json then
    return new;
  end if;
  select coalesce(jsonb_agg(it), '[]'::jsonb) into v_items
    from jsonb_each(new.sections_json) as s(section, meals)
   cross join lateral jsonb_array_elements(
           case when jsonb_typeof(s.meals) = 'array' then s.meals else '[]'::jsonb end) as m(meal)
   cross join lateral jsonb_array_elements(
           case when jsonb_typeof(m.meal -> 'result' -> 'items') = 'array'
                then m.meal -> 'result' -> 'items' else '[]'::jsonb end) as i(it);
  perform public.share_foods_from_items(new.user_id, v_items);
  return new;
exception when others then
  -- Saving the day must never fail because of the shared list.
  raise warning 'share_logged_foods skipped: %', sqlerrm;
  return new;
end;
$$;

drop trigger if exists day_logs_share_foods on public.day_logs;
create trigger day_logs_share_foods
  after insert or update of sections_json on public.day_logs
  for each row execute function public.share_logged_foods();

-- ── Reading the list ────────────────────────────────────────────────────────
create or replace function public.shared_food_numbers(p_keys text[])
returns table (
  food_key     text,
  unit         text,
  kcal         double precision,
  protein      double precision,
  carbs        double precision,
  fat          double precision,
  fiber        double precision,
  contributors integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select f.food_key, f.unit, f.kcal, f.protein, f.carbs, f.fat, f.fiber, 1
    from public.shared_foods f
   where (select auth.uid()) is not null
     and f.food_key in (
           select distinct w.k
             from unnest(coalesce(p_keys, '{}'::text[])) with ordinality as w(k, n)
            where w.n <= 50
              and w.k ~ '^[a-z0-9]{2,80}$')
$$;

comment on function public.shared_food_numbers(text[]) is
  'Per-unit numbers of each requested food on the global food list (shared_foods). Numbers only, no identities. Called by the app''s SharedFoodService.';

-- ── What v1 and v2 left that nothing uses now ───────────────────────────────
drop index if exists public.user_nutrition_memory_food_key_idx;
alter table public.user_nutrition_memory
  drop constraint if exists user_nutrition_memory_app_estimate_shape;
alter table public.user_nutrition_memory
  drop column if exists app_estimate;

-- ── Access ──────────────────────────────────────────────────────────────────
-- Signed-in accounts call the lookup. Everything else runs only inside the
-- lookup or the trigger, as its owner. (food_key no longer backs an index on
-- a table the app writes, so the app needs no EXECUTE on it.)
revoke all on function public.food_key(text) from public, anon, authenticated;
revoke all on function public.food_unit(text) from public, anon, authenticated;
revoke all on function public.food_unit_factor(text) from public, anon, authenticated;
revoke all on function public.is_teen_account(uuid) from public, anon, authenticated;
revoke all on function public.share_foods_from_items(uuid, jsonb, integer) from public, anon, authenticated;
revoke all on function public.share_logged_foods() from public, anon, authenticated;
revoke all on function public.shared_food_numbers(text[]) from public, anon, authenticated;
grant execute on function public.shared_food_numbers(text[]) to authenticated;

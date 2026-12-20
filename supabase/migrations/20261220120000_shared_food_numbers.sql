-- Shared food numbers: the macros people saved for a food, pooled across
-- accounts and served by food name.
--
-- Each account's saved foods (user_nutrition_memory: one row per food the
-- person logged, with their numbers per unit) stay that account's own: RLS
-- still limits every read and write of the table to its owner, and the app's
-- "Remembered" suggestions are built from the person's own logs only.
-- This adds one read path over them for every signed-in account: ask for a
-- food name, get the median numbers other people saved for that food. That is
-- how a new account typing "goatlife oats" gets the macros someone else
-- already worked out, without ever seeing that person's meals.
--
-- What leaves an account, and what never does:
--   * Only numbers per unit, pooled by food name. No user id, meal, date,
--     time, other food or count of uses comes back.
--   * Only for names the caller asks for (no listing; at most 50 a call),
--     matched on a normalised key (public.food_key) so "Goat life oats" and
--     "goatlife oats" are one food.
--   * Single foods only: names with "+", ",", "&", "/", or the words "with",
--     "and", "aur", "n" (a whole meal), or that start with a number (an
--     amount in the name, "2 roti"), are never pooled; nor are meal words
--     such as "lunch".
--   * A teen's foods are never pooled: any sign of being under 18 (the
--     locked guardian-consent birthday, the profile birthday, or the profile
--     age) leaves that account out.
--   * Impossible rows are ignored: no energy, more than 9.5 kcal per g or ml,
--     3000+ kcal for one piece or serving, or more energy from protein than
--     in total.
--   * One vote per account, and the median across accounts, so one person's
--     typo cannot set the number for everyone.
--   * Pooling is live, not a copy: a food someone deletes, or a deleted
--     account (its rows cascade), stops counting at once.
--
-- public.food_key backs an expression index: if its definition ever
-- changes, REINDEX user_nutrition_memory_food_key_idx in the same migration.
-- The app mirrors it exactly in SharedFoodService.keyFor
-- (kynetix_ui/lib/services/shared_food_service.dart); keep the two in step.

-- ── Matching key ────────────────────────────────────────────────────────────
-- Lower case; apostrophes dropped ("lay's" = "lays"); split on anything that
-- is not a-z or 0-9; cosmetic words dropped (the app's FoodNameNormalizer
-- list); a plural "s" dropped from words longer than 3 letters that do not
-- end in "ss"; the words joined with no space.
create or replace function public.food_key(p_name text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select coalesce(string_agg(
           case
             when length(t) > 3 and right(t, 1) = 's' and right(t, 2) <> 'ss' then left(t, -1)
             else t
           end,
           '' order by ord), '')
    from regexp_split_to_table(
           lower(translate(coalesce(p_name, ''), '''’`', '')),
           '[^a-z0-9]+') with ordinality as x(t, ord)
   where t <> ''
     and t not in ('fresh', 'boiled', 'cooked', 'raw', 'plain', 'simple',
                   'homemade', 'home', 'made', 'a', 'an', 'the', 'of')
$$;

comment on function public.food_key(text) is
  'Normalised food-name key for pooling saved food numbers. Mirrored by SharedFoodService.keyFor in the app.';

-- ── A birthday string as a date, or null ────────────────────────────────────
-- profile_json is written by the app; a malformed birthday must not break
-- the lookup, it just counts as unknown.
create or replace function public.safe_iso_date(p_text text)
returns date
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_text is null or p_text !~ '^\d{4}-\d{2}-\d{2}' then
    return null;
  end if;
  return left(p_text, 10)::date;
exception when others then
  return null;
end;
$$;

-- ── The lookup ──────────────────────────────────────────────────────────────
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
  with wanted as (
    select distinct w.k
      from unnest(coalesce(p_keys, '{}'::text[])) with ordinality as w(k, n)
     where w.n <= 50
       and w.k ~ '^[a-z0-9]{2,80}$'
       and w.k not in ('breakfast', 'lunch', 'dinner', 'snack', 'meal',
                       'food', 'brunch', 'supper', 'total')
       and (select auth.uid()) is not null
  ),
  saved as (
    select m.user_id,
           public.food_key(m.canonical_meal) as k,
           u.unit,
           coalesce(m.calories_per_unit, m.calories::double precision) / u.mult as kcal,
           coalesce(m.protein_per_unit, m.protein::double precision) / u.mult as protein,
           m.carbohydrates_per_unit / u.mult as carbs,
           m.fat_per_unit / u.mult as fat,
           m.fiber_per_unit / u.mult as fiber,
           m.updated_at
      from public.user_nutrition_memory m
     cross join lateral (
       select case
                when r in ('g', 'gm', 'gms', 'gram', 'grams') then 'g'
                when r in ('kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms') then 'g'
                when r in ('ml', 'mls', 'milliliter', 'milliliters', 'millilitre', 'millilitres') then 'ml'
                when r in ('l', 'ltr', 'liter', 'liters', 'litre', 'litres') then 'ml'
                when r in ('pc', 'pcs') then 'piece'
                when length(r) > 3 and right(r, 1) = 's' and right(r, 2) <> 'ss' then left(r, -1)
                else r
              end as unit,
              case
                when r in ('kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms',
                           'l', 'ltr', 'liter', 'liters', 'litre', 'litres') then 1000.0
                else 1.0
              end::double precision as mult
         from (select lower(trim(coalesce(nullif(m.reference_unit, ''), 'serving'))) as r) raw
     ) u
     where public.food_key(m.canonical_meal) in (select wanted.k from wanted)
       and m.canonical_meal !~* '[+,&/]|\m(with|and|aur|n)\M'
       and m.canonical_meal !~ '^\s*[0-9]'
       and not exists (
         select 1 from public.guardian_consents g
          where g.user_id = m.user_id
            and g.child_dob > current_date - interval '18 years')
       and not exists (
         select 1 from public.profiles p
          where p.id = m.user_id
            and (p.age < 18
                 or public.safe_iso_date(p.profile_json->>'dateOfBirth')
                    > current_date - interval '18 years'))
  ),
  sane as (
    select s.*
      from saved s
     where s.kcal > 0
       and s.kcal <= case when s.unit in ('g', 'ml') then 9.5 else 3000 end
       and s.protein >= 0
       and s.protein * 4 <= s.kcal * 1.1 + 1
       and (s.carbs is null or s.carbs >= 0)
       and (s.fat is null or s.fat >= 0)
       and (s.fiber is null or s.fiber >= 0)
  ),
  one_per_account as (
    select distinct on (s.user_id, s.k, s.unit) s.*
      from sane s
     order by s.user_id, s.k, s.unit, s.updated_at desc nulls last
  )
  select o.k,
         o.unit,
         percentile_cont(0.5) within group (order by o.kcal),
         percentile_cont(0.5) within group (order by o.protein),
         percentile_cont(0.5) within group (order by o.carbs),
         percentile_cont(0.5) within group (order by o.fat),
         percentile_cont(0.5) within group (order by o.fiber),
         count(*)::integer
    from one_per_account o
   group by o.k, o.unit
$$;

comment on function public.shared_food_numbers(text[]) is
  'Median per-unit macros other adults saved for each requested food key (single foods only, no identities). Called by the app''s SharedFoodService.';

create index if not exists user_nutrition_memory_food_key_idx
  on public.user_nutrition_memory (public.food_key(canonical_meal));

-- Signed-in accounts may call the lookup. They also need EXECUTE on
-- food_key: the index above evaluates it on every insert and update the app
-- makes to its own user_nutrition_memory rows (without it, saving a food
-- fails with "permission denied for function food_key"). It is a pure text
-- function and reveals nothing. safe_iso_date is only run by the lookup, as
-- its owner.
revoke all on function public.food_key(text) from public, anon, authenticated;
revoke all on function public.safe_iso_date(text) from public, anon, authenticated;
revoke all on function public.shared_food_numbers(text[]) from public, anon, authenticated;
grant execute on function public.food_key(text) to authenticated;
grant execute on function public.shared_food_numbers(text[]) to authenticated;

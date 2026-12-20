-- Shared food numbers, v2: pool what the app estimated, never what anyone
-- edited.
--
-- 20261220120000 pooled each account's own saved numbers for a food. Those
-- can be hand edits (a bigger bowl, a home recipe, a typo), and the rule is
-- that an edit stays with the person who made it. So each saved food now
-- also carries what the app proposed for it before any edit
-- (app_estimate), and only that is pooled, and only when it was:
--   * Kyno's AI estimate (source "ai", from text or a photo), or
--   * a scanned pack's label (source "label").
-- Left out:
--   * "library" estimates (every phone has the food library already),
--   * "shared" estimates (they came from the pool; adding them back would
--     only count someone else's numbers again),
--   * "fallback" (the offline guess), and anything else,
--   * every row saved before this change: nothing recorded whether its
--     numbers were edited, so none of them is pooled.
-- The person's own numbers (calories_per_unit and the rest) are never read
-- by the pool. Everything else from 20261220120000 is unchanged: names asked
-- for only, single foods only, teens never pooled, impossible numbers
-- dropped, one vote per account, the median, numbers only.
--
-- The app writes app_estimate as
--   {"unit": "serving", "kcal": 312, "protein": 20, "carbs": 47,
--    "fat": 6, "fiber": 6, "source": "ai"}
-- per one unit (g or ml for metric amounts), the same basis as the row.

alter table public.user_nutrition_memory
  add column if not exists app_estimate jsonb;

alter table public.user_nutrition_memory
  drop constraint if exists user_nutrition_memory_app_estimate_shape;
alter table public.user_nutrition_memory
  add constraint user_nutrition_memory_app_estimate_shape
  check (app_estimate is null
         or (jsonb_typeof(app_estimate) = 'object'
             and octet_length(app_estimate::text) <= 1024));

comment on column public.user_nutrition_memory.app_estimate is
  'What the app proposed for this food before any hand edit, per one unit: {"unit","kcal","protein","carbs","fat","fiber","source"}. Only source "ai" or "label" is pooled for other accounts (shared_food_numbers); the person''s own numbers never are. Null for rows saved before 2026-12-20.';

-- A non-negative JSON number under p_key, or null (a string, a huge value or
-- a missing key never breaks the lookup).
create or replace function public.jsonb_number(p jsonb, p_key text)
returns double precision
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
           when jsonb_typeof(p -> p_key) = 'number' then
             case
               when (p -> p_key)::numeric between 0 and 1000000
                 then (p -> p_key)::numeric::double precision
             end
         end
$$;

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
           public.jsonb_number(m.app_estimate, 'kcal') / u.mult as kcal,
           public.jsonb_number(m.app_estimate, 'protein') / u.mult as protein,
           public.jsonb_number(m.app_estimate, 'carbs') / u.mult as carbs,
           public.jsonb_number(m.app_estimate, 'fat') / u.mult as fat,
           public.jsonb_number(m.app_estimate, 'fiber') / u.mult as fiber,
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
         from (select lower(trim(coalesce(nullif(m.app_estimate ->> 'unit', ''), 'serving'))) as r) raw
     ) u
     where public.food_key(m.canonical_meal) in (select wanted.k from wanted)
       and m.app_estimate ->> 'source' in ('ai', 'label')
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
  'Median per-unit macros the app estimated (AI or pack label, never a hand edit) when other adults logged each requested single food. No identities. Called by the app''s SharedFoodService.';

-- Same access as before: signed-in accounts call the lookup; the helper
-- only runs inside it, as its owner.
revoke all on function public.jsonb_number(jsonb, text) from public, anon, authenticated;
revoke all on function public.shared_food_numbers(text[]) from public, anon, authenticated;
grant execute on function public.shared_food_numbers(text[]) to authenticated;

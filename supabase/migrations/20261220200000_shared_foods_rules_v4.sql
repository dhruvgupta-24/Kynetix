-- Shared foods, v4: stricter rules for what gets onto the global food list.
-- Keeps the owner's rule from v3 (20261220180000): the first adult account to
-- log a food defines it, the list never changes after that, and anyone's own
-- edits stay in their own food memory.
--
-- What changes (owner's decision, 2026-12-20):
--   * Only items the app marks "share": true are offered. The app sets the
--     mark when a person logs a food in the meal editor, except for an
--     untouched offline guess or numbers scaled by the person's learned eating
--     style. App versions before this one never write the mark, so their logs
--     (which could not mark offline guesses) never add to the list.
--   * Only items that are new in a day are offered: editing a meal on an old
--     day, or a new phone merging its history, no longer offers every food of
--     that day again.
--   * Only accounts that are proven adults add (a confirmed 18+, an age of 18
--     or more, or a birthday 18+ years ago). An account with no age yet does
--     not add. Teens never add, as before.
--   * An account can opt out: profiles.share_foods = false (Settings in the
--     app, or on request by email).
--   * A name with a meal word in it ("office lunch") is a meal, not a food.
--   * Numbers must agree with their macros: 4 kcal per g of protein and carbs
--     and 9 per g of fat may not add up to more than 1.3 x the calories, nor
--     (when carbs and fat are known) to less than 0.6 x. This keeps out typos
--     like 50 g protein in a 2 kcal coffee or 50 kcal for 100 g of paneer.
--   * One account's additions are serialised (an advisory lock), so the daily
--     cap of 300 holds when several days upload at once.
--   * Units are trimmed of every kind of space, as the app's unitKey does.
--   * Curators (public.app_curators) can look up, correct and remove entries.

-- ── Opting out ──────────────────────────────────────────────────────────────
alter table public.profiles
  add column if not exists share_foods boolean not null default true;

comment on column public.profiles.share_foods is
  'Whether foods this account logs may be added to the global food list (shared_foods). Default on; the person can switch it off in Settings.';

-- ── Units: trim every kind of space, like Dart's String.trim ────────────────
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
    from (select lower(coalesce(nullif(t, ''), 'serving')) as r
            from (select regexp_replace(
                           coalesce(p_unit, ''),
                           '^[[:space:]\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+|[[:space:]\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+$',
                           '', 'g') as t) y) x
$$;

create or replace function public.food_unit_factor(p_unit text)
returns double precision
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
           when lower(regexp_replace(
                  coalesce(p_unit, ''),
                  '^[[:space:]\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+|[[:space:]\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+$',
                  '', 'g')) in
                ('kg', 'kgs', 'kilo', 'kilos', 'kilogram', 'kilograms',
                 'l', 'ltr', 'liter', 'liters', 'litre', 'litres') then 1000.0
           else 1.0
         end::double precision
$$;

-- ── Proven adults only ──────────────────────────────────────────────────────
create or replace function public.is_adult_account(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not public.is_teen_account(p_user)
     and exists (
           select 1 from public.profiles p
            where p.id = p_user
              and (p.age_confirmed_adult is true
                   or p.age >= 18
                   or public.safe_iso_date(p.profile_json->>'dateOfBirth')
                      <= current_date - interval '18 years'))
$$;

-- ── Adds the new foods among logged items ───────────────────────────────────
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
  if p_user is null or p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    return 0;
  end if;
  if not public.is_adult_account(p_user) then
    return 0;
  end if;
  if exists (select 1 from public.profiles p where p.id = p_user and p.share_foods is false) then
    return 0;
  end if;
  -- Several days of one account can upload at once: count the room one at a time.
  perform pg_advisory_xact_lock(hashtextextended('share_foods:' || p_user::text, 0));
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
       and coalesce(it -> 'share', 'false'::jsonb) = 'true'::jsonb
       and coalesce(it -> 'offlineGuess', 'false'::jsonb) <> 'true'::jsonb
       and coalesce(it -> 'eatingPatternScalarApplied', 'false'::jsonb) <> 'true'::jsonb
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
       and i.name !~* '\m(breakfast|lunch|dinner|snack|snacks|meal|meals|brunch|supper|total|food)\M'
       and i.name !~ '^\s*[0-9]'
  ),
  fit as (
    select distinct on (p.k, p.u) p.*
      from per_unit p
     where p.k ~ '^[a-z0-9]{2,80}$'
       and char_length(p.u) between 1 and 24
       and p.kcal > 0
       and p.kcal <= case when p.u in ('g', 'ml') then 9.5 else 3000 end
       and p.protein >= 0
       and coalesce(p.carbs, 0) >= 0
       and coalesce(p.fat, 0) >= 0
       and coalesce(p.fiber, 0) >= 0
       -- Energy from the macros must agree with the calories.
       and 4 * p.protein + 4 * coalesce(p.carbs, 0) + 9 * coalesce(p.fat, 0)
           <= p.kcal * 1.3 + case when p.u in ('g', 'ml') then 0.05 else 10 end
       and (p.carbs is null or p.fat is null
            or 4 * p.protein + 4 * p.carbs + 9 * p.fat
               >= p.kcal * 0.6 - case when p.u in ('g', 'ml') then 0.05 else 10 end)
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

-- ── The items of a day (sections_json -> meals -> result.items) ─────────────
create or replace function public.day_log_items(p_sections jsonb)
returns setof jsonb
language sql
immutable
set search_path = ''
as $$
  select i.it
    from jsonb_each(case when jsonb_typeof(p_sections) = 'object' then p_sections else '{}'::jsonb end)
         as s(section, meals)
   cross join lateral jsonb_array_elements(
           case when jsonb_typeof(s.meals) = 'array' then s.meals else '[]'::jsonb end) as m(meal)
   cross join lateral jsonb_array_elements(
           case when jsonb_typeof(m.meal -> 'result' -> 'items') = 'array'
                then m.meal -> 'result' -> 'items' else '[]'::jsonb end) as i(it)
$$;

-- ── Only items new to the day are offered ───────────────────────────────────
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
  if tg_op = 'UPDATE' then
    select coalesce(jsonb_agg(x.it), '[]'::jsonb) into v_items
      from (select it from public.day_log_items(new.sections_json) as n(it)
            except
            select it from public.day_log_items(old.sections_json) as o(it)) x;
  else
    select coalesce(jsonb_agg(n.it), '[]'::jsonb) into v_items
      from public.day_log_items(new.sections_json) as n(it);
  end if;
  perform public.share_foods_from_items(new.user_id, v_items);
  return new;
exception when others then
  -- Saving the day must never fail because of the shared list.
  raise warning 'share_logged_foods skipped: %', sqlerrm;
  return new;
end;
$$;

-- ── Curators: look up, correct, remove ──────────────────────────────────────
create or replace function public.curator_shared_foods(p_query text default '', p_limit integer default 50)
returns table (
  food_key   text,
  unit       text,
  name       text,
  kcal       double precision,
  protein    double precision,
  carbs      double precision,
  fat        double precision,
  fiber      double precision,
  created_at timestamptz,
  by_curator boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_q   text := trim(coalesce(p_query, ''));
  v_key text := coalesce(public.food_key(trim(coalesce(p_query, ''))), '');
begin
  perform public.analytics_assert_curator();
  return query
    select f.food_key, f.unit, f.name, f.kcal, f.protein, f.carbs, f.fat, f.fiber, f.created_at,
           exists (select 1 from public.app_curators c where c.user_id = f.created_by)
      from public.shared_foods f
     where v_q = ''
        or (v_key <> '' and strpos(f.food_key, v_key) > 0)
        or strpos(lower(f.name), lower(v_q)) > 0
     order by (v_key <> '' and f.food_key = v_key) desc, f.created_at desc
     limit least(greatest(coalesce(p_limit, 50), 1), 200);
end;
$$;

create or replace function public.curator_set_shared_food(
  p_name    text,
  p_unit    text,
  p_kcal    double precision,
  p_protein double precision,
  p_carbs   double precision default null,
  p_fat     double precision default null,
  p_fiber   double precision default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key  text := public.food_key(trim(coalesce(p_name, '')));
  v_unit text := public.food_unit(p_unit);
begin
  perform public.analytics_assert_curator();
  if v_key is null or v_key !~ '^[a-z0-9]{2,80}$' then
    raise exception 'food name must have 2 to 80 letters or digits' using errcode = '22023';
  end if;
  if char_length(v_unit) not between 1 and 24 then
    raise exception 'unit must be 1 to 24 characters' using errcode = '22023';
  end if;
  if p_kcal is null or p_kcal <= 0
     or p_kcal > (case when v_unit in ('g', 'ml') then 9.5 else 3000 end) then
    raise exception 'calories out of range for this unit' using errcode = '22023';
  end if;
  if p_protein is null or p_protein < 0 or coalesce(p_carbs, 0) < 0
     or coalesce(p_fat, 0) < 0 or coalesce(p_fiber, 0) < 0 then
    raise exception 'macros must not be negative' using errcode = '22023';
  end if;
  insert into public.shared_foods (food_key, unit, name, kcal, protein, carbs, fat, fiber, created_by)
  values (v_key, v_unit, left(trim(p_name), 120), p_kcal, p_protein, p_carbs, p_fat, p_fiber, (select auth.uid()))
  on conflict (food_key, unit) do update
     set name       = excluded.name,
         kcal       = excluded.kcal,
         protein    = excluded.protein,
         carbs      = excluded.carbs,
         fat        = excluded.fat,
         fiber      = excluded.fiber,
         created_by = excluded.created_by,
         created_at = now();
end;
$$;

create or replace function public.curator_delete_shared_food(p_key text, p_unit text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  perform public.analytics_assert_curator();
  delete from public.shared_foods f where f.food_key = p_key and f.unit = p_unit;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

-- ── Access ──────────────────────────────────────────────────────────────────
revoke all on function public.food_unit(text) from public, anon, authenticated;
revoke all on function public.food_unit_factor(text) from public, anon, authenticated;
revoke all on function public.is_adult_account(uuid) from public, anon, authenticated;
revoke all on function public.share_foods_from_items(uuid, jsonb, integer) from public, anon, authenticated;
revoke all on function public.day_log_items(jsonb) from public, anon, authenticated;
revoke all on function public.share_logged_foods() from public, anon, authenticated;
revoke all on function public.curator_shared_foods(text, integer) from public, anon, authenticated;
revoke all on function public.curator_set_shared_food(text, text, double precision, double precision, double precision, double precision, double precision) from public, anon, authenticated;
revoke all on function public.curator_delete_shared_food(text, text) from public, anon, authenticated;
grant execute on function public.curator_shared_foods(text, integer) to authenticated;
grant execute on function public.curator_set_shared_food(text, text, double precision, double precision, double precision, double precision, double precision) to authenticated;
grant execute on function public.curator_delete_shared_food(text, text) to authenticated;

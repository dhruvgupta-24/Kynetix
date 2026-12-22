-- Admin analytics, v2. Three curator-only reads behind the app's Analytics
-- screen:
--
--   analytics_dashboard(days)        everything the overview, usage and health
--                                    views need, in one call and one snapshot
--   analytics_users(days)            one row per account, richer than v1
--   analytics_user_detail(uid, days) one account in depth
--
-- Same rules as v1 (20261020110000_analytics.sql): security definer,
-- analytics_assert_curator() first, UTC days, nothing for anon. The v1
-- functions stay because app builds up to 1.2.0 still call them.
--
-- "This period" is the last `days` whole UTC days including today; "the
-- previous period" is the `days` days before it. Active means at least one
-- app_events row. Every function returns jsonb so a later field needs no
-- drop and recreate.

-- ── Dashboard ───────────────────────────────────────────────────────────────

create or replace function public.analytics_dashboard(days int default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  n       int         := least(greatest(coalesce(days, 30), 1), 365);
  today   date        := (now() at time zone 'utc')::date;
  p_start timestamptz := (today - (n - 1))::timestamp at time zone 'utc';
  q_start timestamptz := (today - (2 * n - 1))::timestamp at time zone 'utc';
begin
  perform public.analytics_assert_curator();
  return jsonb_build_object(
    'generated_at', now(),
    'days', n,

    'headline', jsonb_build_object(
      'total_users', (select count(*) from auth.users),
      'new_users',   (select count(*) from auth.users u where u.created_at >= p_start),
      'new_prev',    (select count(*) from auth.users u where u.created_at >= q_start and u.created_at < p_start),
      'active',      (select count(distinct e.user_id) from public.app_events e where e.created_at >= p_start),
      'active_prev', (select count(distinct e.user_id) from public.app_events e where e.created_at >= q_start and e.created_at < p_start),
      'dau',         (select count(distinct e.user_id) from public.app_events e where e.created_at >= now() - interval '1 day'),
      'wau',         (select count(distinct e.user_id) from public.app_events e where e.created_at >= now() - interval '7 days'),
      'mau',         (select count(distinct e.user_id) from public.app_events e where e.created_at >= now() - interval '30 days'),
      -- Average daily actives over the last 30 days; over MAU it is stickiness.
      'avg_dau_30',  (select round(coalesce(sum(d.c), 0)::numeric / 30, 2)
                      from (select count(distinct e.user_id) as c
                            from public.app_events e
                            where e.created_at >= (today - 29)::timestamp at time zone 'utc'
                            group by (e.created_at at time zone 'utc')::date) d),
      -- Active in the previous period, not in this one.
      'went_quiet',  (select count(*) from (
                        select e.user_id from public.app_events e where e.created_at >= q_start and e.created_at < p_start
                        except
                        select e.user_id from public.app_events e where e.created_at >= p_start) q)
    ),

    'series', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'day',       g.day,
               'active',    coalesce(a.active, 0),
               'new_users', coalesce(s.cnt, 0),
               'meals',     coalesce(a.meals, 0),
               'workouts',  coalesce(a.workouts, 0),
               'kyno',      coalesce(a.kyno, 0),
               'errors',    coalesce(er.cnt, 0),
               'ai',        coalesce(ai.requests, 0)
             ) order by g.day), '[]'::jsonb)
      from (select today - i as day from generate_series(0, n - 1) as i) g
      left join (
        select (e.created_at at time zone 'utc')::date as d,
               count(distinct e.user_id) as active,
               count(*) filter (where e.name = 'meal_logged') as meals,
               count(*) filter (where e.name = 'workout_finished') as workouts,
               count(*) filter (where e.name = 'kyno_message_sent') as kyno
        from public.app_events e
        where e.created_at >= p_start
        group by 1
      ) a on a.d = g.day
      left join (
        select (u.created_at at time zone 'utc')::date as d, count(*) as cnt
        from auth.users u where u.created_at >= p_start group by 1
      ) s on s.d = g.day
      left join (
        select (c.created_at at time zone 'utc')::date as d, count(*) as cnt
        from public.client_errors c where c.created_at >= p_start group by 1
      ) er on er.d = g.day
      left join public.ai_global_usage ai on ai.day = g.day
    ),

    -- People who joined this period, and how far each got.
    'funnel', (
      select jsonb_build_object(
        'joined',      count(*),
        'onboarded',   count(*) filter (where exists (select 1 from public.app_events e where e.user_id = j.id and e.name = 'onboarding_done')
                                           or exists (select 1 from public.profiles p where p.id = j.id and p.goal is not null and p.age is not null)),
        'logged_meal', count(*) filter (where exists (select 1 from public.app_events e where e.user_id = j.id and e.name = 'meal_logged')),
        'trained',     count(*) filter (where exists (select 1 from public.app_events e where e.user_id = j.id and e.name = 'workout_finished')
                                           or exists (select 1 from public.workout_sessions w where w.user_id = j.id)),
        'came_back',   count(*) filter (where exists (select 1 from public.app_events e where e.user_id = j.id
                                                        and (e.created_at at time zone 'utc')::date > (j.created_at at time zone 'utc')::date)),
        'active_7d',   count(*) filter (where exists (select 1 from public.app_events e where e.user_id = j.id and e.created_at >= now() - interval '7 days'))
      )
      from (select u.id, u.created_at from auth.users u where u.created_at >= p_start) j
    ),

    -- Weekly signup cohorts, last 8 weeks. Cell k: of the cohort members
    -- whose week k has begun, the share active during days [7k, 7k + 7)
    -- after their own signup. Week 0 is always everyone, so it is left out.
    'retention', (
      with c as (
        select u.id, u.created_at, date_trunc('week', u.created_at at time zone 'utc')::date as wk
        from auth.users u
        where u.created_at >= (date_trunc('week', now() at time zone 'utc') - interval '7 weeks') at time zone 'utc'
      ),
      cells as (
        select c.wk, k,
               count(*) filter (where c.created_at + make_interval(days => 7 * k) <= now()) as eligible,
               count(*) filter (where c.created_at + make_interval(days => 7 * k) <= now()
                                  and exists (select 1 from public.app_events e
                                              where e.user_id = c.id
                                                and e.created_at >= c.created_at + make_interval(days => 7 * k)
                                                and e.created_at <  c.created_at + make_interval(days => 7 * (k + 1)))) as retained
        from c cross join generate_series(1, 7) as k
        group by c.wk, k
      )
      select coalesce(jsonb_agg(jsonb_build_object(
               'week',  w.wk,
               'users', (select count(*) from c c2 where c2.wk = w.wk),
               'cells', coalesce((select jsonb_agg(jsonb_build_object('k', x.k, 'eligible', x.eligible, 'retained', x.retained) order by x.k)
                                  from cells x where x.wk = w.wk and x.eligible > 0), '[]'::jsonb)
             ) order by w.wk desc), '[]'::jsonb)
      from (select distinct c.wk from c) w
    ),

    -- Feature adoption this period: events and distinct users per feature.
    'features', (
      with ev as (
        select e.user_id, e.name, e.props from public.app_events e where e.created_at >= p_start
      ),
      f(ord, key, name, prop, val) as (values
        (1,  'meal_logged',      'meal_logged',       null,        null),
        (2,  'meal_photo',       'meal_logged',       'method',    'photo'),
        (3,  'barcode_scanned',  'barcode_scanned',   null,        null),
        (4,  'meal_edited',      'meal_edited',       null,        null),
        (5,  'workout_started',  'workout_started',   null,        null),
        (6,  'workout_finished', 'workout_finished',  null,        null),
        (7,  'kyno_message_sent','kyno_message_sent', null,        null),
        (8,  'kyno_photo',       'kyno_message_sent', 'has_photo', 'true'),
        (9,  'share_exported',   'share_exported',    null,        null),
        (10, 'widget_pinned',    'widget_pinned',     null,        null),
        (11, 'health_connected', 'health_connected',  null,        null),
        (12, 'targets_changed',  'targets_changed',   null,        null),
        (13, 'feedback_sent',    'feedback_sent',     null,        null)
      )
      select jsonb_build_object(
        'active', (select count(distinct ev.user_id) from ev),
        'items', (select jsonb_agg(jsonb_build_object('key', f.key, 'events', x.events, 'users', x.users) order by f.ord)
                  from f cross join lateral (
                    select count(*) as events, count(distinct ev.user_id) as users
                    from ev
                    where ev.name = f.name and (f.prop is null or ev.props ->> f.prop = f.val)
                  ) x),
        'meal_methods', coalesce((select jsonb_object_agg(m.method, m.c) from (
                          select coalesce(ev.props ->> 'method', 'text') as method, count(*) as c
                          from ev where ev.name = 'meal_logged' group by 1) m), '{}'::jsonb),
        'barcode_found', (select count(*) from ev where ev.name = 'barcode_scanned' and ev.props ->> 'found' = 'true'),
        'tabs', coalesce((select jsonb_object_agg(t.tab, t.c) from (
                  select ev.props ->> 'tab' as tab, count(*) as c
                  from ev where ev.name = 'screen_view' and ev.props ? 'tab' group by 1) t), '{}'::jsonb),
        'workout', (select jsonb_build_object(
                      'finished',     count(*),
                      'avg_sets',     round(avg(case when ev.props ->> 'sets' ~ '^\d+$' then (ev.props ->> 'sets')::numeric end), 1),
                      'avg_minutes',  round(avg(case when ev.props ->> 'duration_min' ~ '^\d+$' then (ev.props ->> 'duration_min')::numeric end), 1),
                      'prs',          coalesce(sum(case when ev.props ->> 'prs' ~ '^\d+$' then (ev.props ->> 'prs')::int end), 0))
                    from ev where ev.name = 'workout_finished')
      )
    ),

    -- The newest version and Android build each active person used.
    'versions', (
      select coalesce(jsonb_agg(jsonb_build_object('version', v.version, 'users', v.users) order by v.users desc, v.version desc), '[]'::jsonb)
      from (
        select l.app_version as version, count(*) as users
        from (select distinct on (e.user_id) e.user_id, e.app_version
              from public.app_events e
              where e.created_at >= p_start and e.app_version is not null
              order by e.user_id, e.created_at desc) l
        group by l.app_version
      ) v
    ),
    'platforms', (
      select coalesce(jsonb_agg(jsonb_build_object('platform', v.platform, 'users', v.users) order by v.users desc, v.platform), '[]'::jsonb)
      from (
        select l.platform, count(*) as users
        from (select distinct on (e.user_id) e.user_id, e.platform
              from public.app_events e
              where e.created_at >= p_start and e.platform is not null
              order by e.user_id, e.created_at desc) l
        group by l.platform
      ) v
    ),

    'quality', jsonb_build_object(
      'errors',      (select count(*) from public.client_errors c where c.created_at >= p_start),
      'errors_prev', (select count(*) from public.client_errors c where c.created_at >= q_start and c.created_at < p_start),
      'error_users', (select count(distinct c.user_id) from public.client_errors c where c.created_at >= p_start),
      'top_errors',  (select coalesce(jsonb_agg(to_jsonb(t) order by t.hits desc, t.last_at desc), '[]'::jsonb) from (
                        select coalesce(nullif(c.error_type, ''), 'error') as type,
                               left(split_part(coalesce(c.message, ''), E'\n', 1), 160) as message,
                               count(*) as hits,
                               count(distinct c.user_id) as users,
                               max(c.created_at) as last_at,
                               (array_agg(distinct c.app_version) filter (where c.app_version is not null))[1:3] as versions
                        from public.client_errors c
                        where c.created_at >= p_start
                        group by 1, 2
                        order by 3 desc, 5 desc
                        limit 6) t),
      'cold_starts',    (select count(*) from public.app_events e
                         where e.name = 'app_open' and e.created_at >= p_start and e.props ->> 'cold_start_ms' ~ '^\d+$'),
      'cold_start_p50', (select round(percentile_cont(0.5) within group (order by (e.props ->> 'cold_start_ms')::numeric))
                         from public.app_events e
                         where e.name = 'app_open' and e.created_at >= p_start and e.props ->> 'cold_start_ms' ~ '^\d+$'),
      'cold_start_p90', (select round(percentile_cont(0.9) within group (order by (e.props ->> 'cold_start_ms')::numeric))
                         from public.app_events e
                         where e.name = 'app_open' and e.created_at >= p_start and e.props ->> 'cold_start_ms' ~ '^\d+$'),
      'feedback',     (select count(*) from public.feedback f where f.created_at >= p_start),
      'kyno_reports', (select count(*) from public.kyno_reports k where k.created_at >= p_start)
    ),

    'ai', jsonb_build_object(
      'requests',      (select coalesce(sum(g.requests), 0) from public.ai_global_usage g where g.day >= today - (n - 1)),
      'requests_prev', (select coalesce(sum(g.requests), 0) from public.ai_global_usage g where g.day >= today - (2 * n - 1) and g.day < today - (n - 1)),
      'images',        (select coalesce(sum(g.images), 0) from public.ai_global_usage g where g.day >= today - (n - 1)),
      'users',         (select count(distinct a.user_id) from public.ai_usage a where a.day >= today - (n - 1) and a.requests > 0),
      'chatgpt_linked',(select count(*) from public.user_openai_links o where o.is_connected)
    ),

    'audience', jsonb_build_object(
      'ages', coalesce((select jsonb_object_agg(x.b, x.c) from (
                select case when p.age is null then 'unknown' when p.age < 18 then 'teen' else 'adult' end as b, count(*) as c
                from public.profiles p group by 1) x), '{}'::jsonb),
      'goals', coalesce((select jsonb_object_agg(x.g, x.c) from (
                 select coalesce(nullif(trim(p.goal), ''), 'Not set') as g, count(*) as c
                 from public.profiles p group by 1) x), '{}'::jsonb),
      'sign_in', coalesce((select jsonb_object_agg(i.provider, i.c) from (
                   select i2.provider, count(distinct i2.user_id) as c from auth.identities i2 group by 1) i), '{}'::jsonb),
      'share_foods_off',  (select count(*) from public.profiles p where p.share_foods = false),
      'shared_foods',     (select count(*) from public.shared_foods),
      'shared_foods_new', (select count(*) from public.shared_foods s where s.created_at >= p_start)
    )
  );
end;
$$;

-- ── Users ───────────────────────────────────────────────────────────────────
-- One object per account, most recently seen first. Period counts cover the
-- last `days` days; `strip` is events per UTC day for the last 14 days,
-- oldest first; days_logged and workouts_total are all-time, from the
-- synced logs (they predate the analytics events).

create or replace function public.analytics_users(days int default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  n       int         := least(greatest(coalesce(days, 30), 1), 365);
  today   date        := (now() at time zone 'utc')::date;
  p_start timestamptz := (today - (n - 1))::timestamp at time zone 'utc';
  s_start timestamptz := (today - 13)::timestamp at time zone 'utc';
begin
  perform public.analytics_assert_curator();
  return (
    with ev as (
      select e.user_id,
             count(distinct (e.created_at at time zone 'utc')::date) as active_days,
             count(*) filter (where e.name = 'meal_logged') as meals,
             count(*) filter (where e.name = 'workout_finished') as workouts,
             count(*) filter (where e.name = 'kyno_message_sent') as kyno
      from public.app_events e
      where e.created_at >= p_start
      group by e.user_id
    ),
    latest as (
      select distinct on (e.user_id) e.user_id, e.created_at, e.app_version, e.platform
      from public.app_events e
      order by e.user_id, e.created_at desc
    ),
    strip as (
      select x.user_id, jsonb_agg(coalesce(y.c, 0) order by x.d) as days14
      from (select u.id as user_id, g.d
            from auth.users u cross join (select today - i as d from generate_series(0, 13) as i) g) x
      left join (select e.user_id, (e.created_at at time zone 'utc')::date as d, count(*) as c
                 from public.app_events e where e.created_at >= s_start group by 1, 2) y
        on y.user_id = x.user_id and y.d = x.d
      group by x.user_id
    ),
    er as (select c.user_id, count(*) as c from public.client_errors c where c.created_at >= p_start group by 1),
    ai as (select a.user_id, sum(a.requests) as r from public.ai_usage a where a.day >= today - (n - 1) group by 1),
    dl as (select d.user_id, count(*) as c from public.day_logs d group by 1),
    ws as (select w.user_id, count(*) as c from public.workout_sessions w group by 1),
    idn as (select i.user_id, jsonb_agg(distinct i.provider) as providers from auth.identities i group by 1)
    select coalesce(jsonb_agg(jsonb_build_object(
             'user_id',        u.id,
             'email',          u.email,
             'name',           nullif(trim(p.name), ''),
             'signed_up_at',   u.created_at,
             'last_seen_at',   coalesce(l.created_at, u.last_sign_in_at),
             'age',            p.age,
             'goal',           p.goal,
             'providers',      coalesce(idn.providers, '[]'::jsonb),
             'app_version',    l.app_version,
             'platform',       l.platform,
             'active_days',    coalesce(ev.active_days, 0),
             'meals',          coalesce(ev.meals, 0),
             'workouts',       coalesce(ev.workouts, 0),
             'kyno',           coalesce(ev.kyno, 0),
             'errors',         coalesce(er.c, 0),
             'ai_requests',    coalesce(ai.r, 0),
             'days_logged',    coalesce(dl.c, 0),
             'workouts_total', coalesce(ws.c, 0),
             'strip',          coalesce(st.days14, '[]'::jsonb)
           ) order by coalesce(l.created_at, u.last_sign_in_at) desc nulls last), '[]'::jsonb)
    from auth.users u
    left join public.profiles p on p.id = u.id
    left join ev     on ev.user_id = u.id
    left join latest l on l.user_id = u.id
    left join strip st on st.user_id = u.id
    left join er     on er.user_id = u.id
    left join ai     on ai.user_id = u.id
    left join dl     on dl.user_id = u.id
    left join ws     on ws.user_id = u.id
    left join idn    on idn.user_id = u.id
  );
end;
$$;

-- ── One account ─────────────────────────────────────────────────────────────

create or replace function public.analytics_user_detail(uid uuid, days int default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  n       int         := least(greatest(coalesce(days, 30), 1), 365);
  today   date        := (now() at time zone 'utc')::date;
  p_start timestamptz := (today - (n - 1))::timestamp at time zone 'utc';
begin
  perform public.analytics_assert_curator();
  if not exists (select 1 from auth.users u where u.id = uid) then
    return null;
  end if;
  return jsonb_build_object(
    'profile', (
      select jsonb_build_object(
        'email',           u.email,
        'name',            nullif(trim(p.name), ''),
        'age',             p.age,
        'goal',            p.goal,
        'signed_up_at',    u.created_at,
        'last_sign_in_at', u.last_sign_in_at,
        'providers',       coalesce((select jsonb_agg(distinct i.provider) from auth.identities i where i.user_id = u.id), '[]'::jsonb),
        'share_foods',     p.share_foods,
        'chatgpt',         coalesce((select o.is_connected from public.user_openai_links o where o.user_id = u.id), false)
      )
      from auth.users u left join public.profiles p on p.id = u.id
      where u.id = uid
    ),
    'totals', jsonb_build_object(
      'days_logged',  (select count(*) from public.day_logs d where d.user_id = uid),
      'workouts',     (select count(*) from public.workout_sessions w where w.user_id = uid),
      'events',       (select count(*) from public.app_events e where e.user_id = uid),
      'first_event',  (select min(e.created_at) from public.app_events e where e.user_id = uid),
      'kyno',         (select count(*) from public.app_events e where e.user_id = uid and e.name = 'kyno_message_sent'),
      'ai_requests',  (select coalesce(sum(a.requests), 0) from public.ai_usage a where a.user_id = uid),
      'achievements', (select count(*) from public.user_achievements x where x.user_id = uid),
      'shared_foods', (select count(*) from public.shared_foods s where s.created_by = uid)
    ),
    'series', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'day',      g.day,
               'events',   coalesce(a.events, 0),
               'meals',    coalesce(a.meals, 0),
               'workouts', coalesce(a.workouts, 0),
               'kyno',     coalesce(a.kyno, 0),
               'ai',       coalesce(ai.requests, 0)
             ) order by g.day), '[]'::jsonb)
      from (select today - i as day from generate_series(0, n - 1) as i) g
      left join (
        select (e.created_at at time zone 'utc')::date as d,
               count(*) as events,
               count(*) filter (where e.name = 'meal_logged') as meals,
               count(*) filter (where e.name = 'workout_finished') as workouts,
               count(*) filter (where e.name = 'kyno_message_sent') as kyno
        from public.app_events e
        where e.user_id = uid and e.created_at >= p_start
        group by 1
      ) a on a.d = g.day
      left join public.ai_usage ai on ai.user_id = uid and ai.day = g.day
    ),
    'versions', (
      select coalesce(jsonb_agg(to_jsonb(v) order by v.last_at desc), '[]'::jsonb)
      from (select e.app_version as version, min(e.created_at) as first_at, max(e.created_at) as last_at
            from public.app_events e where e.user_id = uid and e.app_version is not null group by 1) v
    ),
    'platforms', (
      select coalesce(jsonb_agg(to_jsonb(v) order by v.last_at desc), '[]'::jsonb)
      from (select e.platform, max(e.created_at) as last_at
            from public.app_events e where e.user_id = uid and e.platform is not null group by 1) v
    ),
    'errors', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb)
      from (select c.created_at, coalesce(nullif(c.error_type, ''), 'error') as type,
                   left(split_part(coalesce(c.message, ''), E'\n', 1), 200) as message, c.app_version
            from public.client_errors c where c.user_id = uid
            order by c.created_at desc limit 10) t
    ),
    'timeline', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb)
      from (select e.created_at, e.name, e.props, e.session_id, e.app_version
            from public.app_events e where e.user_id = uid
            order by e.created_at desc limit 200) t
    )
  );
end;
$$;

revoke execute on function public.analytics_dashboard(int)         from public, anon;
revoke execute on function public.analytics_users(int)             from public, anon;
revoke execute on function public.analytics_user_detail(uuid, int) from public, anon;
grant execute on function public.analytics_dashboard(int)          to authenticated;
grant execute on function public.analytics_users(int)              to authenticated;
grant execute on function public.analytics_user_detail(uuid, int)  to authenticated;

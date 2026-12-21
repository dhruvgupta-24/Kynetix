-- Retention jobs, run nightly by pg_cron.
--
-- app_events_purge_old() (20261106120000_hardening) was written for this but
-- never scheduled: pg_cron was not enabled, so usage events piled up with no
-- end date. Error reports had no purge at all. Both keep 180 days; anything
-- older is no longer useful for spotting what breaks or what gets used.
-- Account deletion still removes a person's rows at once (unchanged).
--
-- Re-runnable: a job with the same name is replaced, never duplicated.

create extension if not exists pg_cron;

select cron.unschedule(jobid) from cron.job where jobname in ('app-events-retention', 'client-errors-retention');

select cron.schedule(
  'app-events-retention',
  '17 3 * * *',
  $c$select public.app_events_purge_old(180)$c$
);

select cron.schedule(
  'client-errors-retention',
  '23 3 * * *',
  $c$delete from public.client_errors where created_at < now() - interval '180 days'$c$
);

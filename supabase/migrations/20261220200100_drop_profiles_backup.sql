-- A copy of profiles taken before an old rollback: 7 rows of names, emails,
-- phone numbers and ages, read by nothing and never cleaned when an account
-- is deleted. Dropped at the owner's request (2026-12-20).
drop table if exists public.profiles_backup_pre_rollback;

-- =============================================================================
-- Per-user time display: 12-hour (5:00 PM) or 24-hour (17:00).
-- Owner decision 2026-12-19. Display only: times are still stored as
-- timestamptz and always shown in the venue's time zone.
-- Signed-out visitors get 12-hour (the app's default, not stored anywhere).
-- =============================================================================

alter table public.profiles
  add column time_format text not null default '12h'
    constraint profiles_time_format_check check (time_format in ('12h', '24h'));

-- Users may change their own setting. The existing "profiles: update own"
-- policy already limits updates to the user's own row.
grant update (time_format) on public.profiles to authenticated;

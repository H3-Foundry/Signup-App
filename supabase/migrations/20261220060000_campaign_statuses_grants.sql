-- =============================================================================
-- Tighten table privileges on campaign_statuses.
--
-- Found while preparing the prod project (2026-12-20): every other public
-- table starts with `revoke all ... from anon, authenticated` and then grants
-- only what the app needs. campaign_statuses (added in
-- 20261218221020_campaign_status_and_blocks) skipped the revoke, so on dev it
-- kept the project's default privileges: anon and authenticated could
-- INSERT/UPDATE/DELETE/TRUNCATE/REFERENCES/TRIGGER/MAINTAIN it.
--
-- Not exploitable through the app's API: RLS only allows admins to write
-- (anon has no write policy at all), and the Data API cannot issue TRUNCATE.
-- This makes the privileges match the other lookup tables anyway, and makes
-- dev and prod identical whatever each project's default privileges are.
-- =============================================================================

revoke all on public.campaign_statuses from anon, authenticated;

grant select on public.campaign_statuses to anon, authenticated;
grant insert, update, delete on public.campaign_statuses to authenticated;  -- RLS: admins only

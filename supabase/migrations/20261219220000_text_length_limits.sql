-- =============================================================================
-- Length limits in the database for the free-text fields the app already
-- limits (owner request 2026-12-19). The app checks first and shows a clear
-- message; these stop anything that bypasses the app (a direct API call)
-- from storing huge text that the public pages would then render.
-- Existing dev data was checked first: all values fit.
-- =============================================================================

alter table public.sessions
  add constraint sessions_title_length
    check (length(btrim(title)) between 1 and 120),
  add constraint sessions_description_length
    check (length(description) <= 4000),
  add constraint sessions_recap_length
    check (length(recap) <= 10000);

alter table public.campaigns
  add constraint campaigns_name_length
    check (length(btrim(name)) between 1 and 80);

-- =============================================================================
-- Campaign starting level and description (owner decisions 2026-12-19)
-- =============================================================================
-- 1. start_min_level / start_max_level: the character level range a campaign
--    starts at (both optional, 1 to 20, same rules as sessions.min_level /
--    max_level). Display only, like the session levels: claim_seat() does not
--    check character levels, because most characters have no level entered.
--    The session form (next PR) pre-fills a new session's levels from the
--    campaign's previous session, or from these when there is none. That is
--    done in the app, where the DM sees and can change the values before
--    saving, not by a trigger.
-- 2. description: public free text for players (house rules, banned classes
--    or weapons, AL rules, ...). Plain text; line breaks are kept. Up to 4000
--    characters. Called "Description" in the app, so it isn't confused with
--    session recaps.
-- Both are readable by everyone (existing "campaigns: public read" policy)
-- and editable by the campaign's DMs and admins (existing update policy,
-- plus the column grant below).
-- =============================================================================

alter table public.campaigns
  add column start_min_level smallint check (start_min_level between 1 and 20),
  add column start_max_level smallint check (start_max_level between 1 and 20),
  add column description     text     check (length(description) <= 4000),
  add constraint campaigns_start_level_order
    check (start_min_level is null or start_max_level is null or start_min_level <= start_max_level);

grant update (start_min_level, start_max_level, description) on public.campaigns to authenticated;

# Progress

Update this at the end of every thread so the next one can pick up cleanly.

## Done

- 2026-12-13: Added `docs/HANDOFF.md` (requirements and plan), `CLAUDE.md` (rules for every thread) and this file.
- 2026-12-17: Phase 1, Step 0 done. Next.js scaffold merged (PR #1). The repo is connected to Vercel (Hobby, team `h3-foundry`, project `signup-app`). The branch preview and the production deploy of `main` both built and served the hello-world page.

- 2026-12-17: Dev Supabase project `signup-app-dev` created (org H3 Foundry, free plan, us-east-1, Postgres 17). Phase 1 migration applied as version `20261217214759`; schema verified identical to the local test database; 41-case smoke test (`supabase/tests/remote/smoke_test.sql`) passed and rolled back. No prod project yet.

- 2026-12-18: Phase 1, Step 1 done on dev (PR #5). Discord login via Supabase Auth: `/login`, `/auth/callback` (PKCE), session refresh in `src/proxy.ts`, `/account` "signed in as" check reading the own profile row through RLS. The owner signed in on the preview and the `handle_new_user()` trigger created the profile row with the correct values.

- 2026-12-18: Public session board on `/` (phase 1, step 2, item 1). Reads the `session_board` and `session_roster` views, shows upcoming sessions (not yet ended) soonest first, with campaign filter links (`/?campaign=<id>`). Times shown in the venue's time zone via `Intl.DateTimeFormat`, with CST/CDT. Cancelled sessions stay listed, struck through, without a roster. Deployments with no Supabase env vars show a "not connected" notice instead of failing. Checked locally against a fake API with sample data; not yet checked against real dev data (dev has no sessions).

- 2026-12-18: Profile page at `/profile` (phase 1, step 2). Edit display name; list own characters (from `character_summary`, filtered by owner because DMs can also read their campaigns' characters); add a character (name, optional species, optional campaign); rename; activate/deactivate through `set_character_active()`. No delete. DM-blocked characters show a notice; the player can still toggle active but can't lift the block, and `claim_seat` refuses them. `/account` redirects to `/profile`. The database side was tested on dev with `supabase/tests/remote/profile_test.sql` (30/30, rolled back). Classes (`character_classes`) are not editable in the UI yet.

- 2026-12-18 (migration `20261218221020_campaign_status_and_blocks`, owner decisions): `campaign_statuses` lookup table (active, paused, inactive, completed; the app checks `allows_signups`, never a key), every campaign has a `status_id` (default active). `claim_seat` refuses a character from another campaign (`CHARACTER_WRONG_CAMPAIGN`) and campaigns whose status doesn't allow signups (`CAMPAIGN_NOT_OPEN`). Players must pick a campaign when adding a character and can't change it afterwards; to play the same character elsewhere they add it again there (same name allowed). Players change `active` only through `set_character_active()`, which refuses to let them reactivate a DM-blocked character (`CHARACTER_BLOCKED`); DMs and admins still can. Profile page updated to match. Tests: local suite updated; smoke test 41/41 and profile test 35/35 on local Postgres, then both passed again on dev after the migration was applied there (2026-12-18). The owner checked the profile page on the preview.

- 2026-12-19: Signup and cancel on the board (phase 1, step 2). Signed-in players see, on each card: a signup form (pick one of their active, unblocked characters in that session's campaign, optional note to the DM), or "signed up as X" with a two-step cancel, or why they can't sign up (started, campaign not taking signups, not open yet with the open time in Central, full, a seat in an overlapping session, no active character in the campaign, with a link to the profile). Signed-out visitors get "Sign in to sign up", and login now returns to the page that sent them (`?next=`). `claim_seat()`/`cancel_signup()` enforce every rule; the app maps their codes to sentences (`src/app/signup-actions.ts`). Owner decision: cancels lock at the session's start time (migration `20261219050000_cancel_locks_at_start`, `SESSION_STARTED`). Tests: local suite updated, new hosted test `supabase/tests/remote/signup_test.sql` (30/30 on local Postgres). UI checked on an iPhone-sized screen against a fake API. Migration applied to dev 2026-12-19 (history row renamed from the MCP-assigned version to `20261219050000` to match the file); `signup_test.sql` then passed 30/30 on dev and rolled back; advisors unchanged. The owner checked signup, cancel and the return-to-session flow on the preview with a real login (2026-12-19) and accepted the milestone; layout is parked (see Parking lot). Follow-up in the same PR (owner feedback): a card's "Go to your profile" link carries `?campaign=<id>&from=<session id>`; the profile pre-picks that campaign and, after adding or reactivating a character, redirects back to that card (`/#s-<id>`, only that exact shape is accepted). A plain profile visit shows a "Sign up for a session" link after an add or reactivation.

- 2026-12-19: Session recaps (owner's design, 2026-12-18). The board ends with "Recent sessions": the 3 most recent sessions that have ended (newest first, following the campaign filter), each with a folded "Recap" and a link to its campaign page. `/campaigns/[id]` lists every past session of that campaign, newest first, newest recap open. Cancelled sessions are left out (nothing to recap); "No recap yet." when `recap` is empty. Reads `session_board.recap` and `campaigns` (both already public), so no migration. A malformed or unknown campaign id shows the 404 page (HTTP status is 200 because the page streams; fine for now). Checked on an iPhone-sized screen against a fake API, then by the owner on the preview against dev (2026-12-19) with three `[TEST] Past:` sessions (one with a recap, one without, one cancelled): all behaved as expected. Remove them with `delete from public.sessions where title like '[TEST] Past:%';`. DMs can't write recaps in the app yet: that comes with the DM pages.

- 2026-12-19: DM/admin guards in the database (PR #14, migration `20261219180000_dm_admin_guards`, applied to dev 2026-12-19 with the owner's OK; history row renamed to match the file). Campaign staff and a session's own DM keep manager rights only while their role is `dm` or `admin`; `sessions.dm_id` must name a DM or admin (`DM_NOT_ELIGIBLE`, checked only when set or changed); campaign staff update only the columns the app edits; `public.list_dms()` lists DM names for the fill-in picker (players get none). Test `supabase/tests/remote/dm_admin_test.sql`: 49/49 on local Postgres and on dev (18 fail without the migration). Owner decisions: any DM may create their own campaigns without admin approval; admins get a small roles page (planned PR). The owner's dev profile is now `admin`.

- 2026-12-19: Campaigns page for DMs and admins (`/manage`). Lists the campaigns the user runs (admins: all), "New campaign" form, and an edit page per campaign (name, type, status, usual table, default signup-open and priority-open times as "N days before at HH:MM"). Creator becomes the campaign's DM (database trigger). Players see "this page is for DMs and admins"; the database refuses their changes anyway. The profile page links to it for DMs and admins. The form keeps what was typed after a validation error. Checked on an iPhone-sized screen against a fake API as DM, admin, player and signed out; not yet on dev. Same PR, owner request: migration `20261219200000_campaign_levels_description` adds an optional starting character-level range (`start_min_level`/`start_max_level`, display only) and a public `description` (up to 4000 characters, shown as "Description" on the campaign page). Owner decision: a new session's levels default to the campaign's previous session, else the starting level (done in the session form, PR 3).

## Next

1. Phase 1 step 2, remaining DM/admin pieces: create/edit sessions (seat cap, times, venue/table, fill-in DM, publish/cancel), recap editor, admin roles page.
2. Optional small migration: indexes for the unindexed foreign keys the advisor lists (`docs/schema-review-notes.md`).

## Parking lot

- (2026-12-19, owner) Archived characters: a third character state (Active / Deactivated / Archived) and a toggle on the profile page that shows one state at a time, so a long character list stays tidy. Plan, interactions with DM blocks and campaign statuses, and open questions: `docs/HANDOFF.md` section 7, "Planned: archived characters". Not built.

- (2026-12-19, owner) Page layout and navigation. The board and profile pages show every piece of information and every action at once, with no clear choice between "back to the sessions" and "sign up". Work out the page structure first (for example a board to browse, a page per session with the signup on it, and a characters page), then restyle together with the visual design. The signup and cancel logic is not affected.

- (2026-12-18, owner) Optional class, subclass and class level per character, with the character level calculated as the sum of class levels. The schema already supports this: the `character_classes` table (multiclass rows, total capped at 20) and `character_summary.total_level`. Only the profile page UI is missing.

## Decisions

- 2026-12-19 (owner): player-facing message text stays in code, gathered in `src/lib/messages.ts` and keyed by the database's refusal codes (`SESSION_FULL`, `CHARACTER_BLOCKED`, ...). Changing wording = edit that file and redeploy. Move it to a `messages (code, text)` table only if admins need to edit text without a deploy.

- 2026-12-17: Supabase advisor "security definer view" findings on `session_board`/`session_roster` accepted by the owner; move private columns to separate tables later only if needed.
- 2026-12-17: Phase 1 schema reviewed as a draft through 4 revisions, then written as one migration. Notes, gaps and choices: `docs/schema-review-notes.md`. Local tests: `supabase/tests/local/run_tests.sh` (plain Postgres with an auth stub, not Supabase).
- Supabase CLI config is `supabase/config.jsonc` (CLI 3.x). Internal SQL functions live in schema `private`, not exposed by the Data API.

- Stack, rules and phase plan as in `docs/HANDOFF.md` sections 3 and 4.
- Step 0 scaffold (PR #1): Next.js 16.5.1, App Router, TypeScript, `src/` directory, ESLint. No Tailwind until the visual style is settled.
- 2026-12-17: No personal names in the public repo. Refer to people by role ("the owner", "the current DM"). The original handoff with names stays in the owner's private project files.

- 2026-12-17: `vercel.json` pins `"framework": "nextjs"`, because the project was imported before the app existed and Vercel picked the "Other" preset (build failed with `STATIC_BUILD_NO_OUT_DIR`). The dashboard preset has also been set to Next.js.
- Vercel only builds pushes made after the repo is connected. To get a preview for an older branch, push a new commit to it.

- 2026-12-18: Discord metadata keys verified on a real login (`auth.users.raw_user_meta_data`): `iss`, `sub`, `name` (`username#0` for new-style usernames, so don't use it as the username), `full_name` (the username), `provider_id` (= `sub`, the Discord ID), `custom_claims.global_name` (Discord display name), `email`, `email_verified`, `phone_verified`, `picture` and `avatar_url` (same URL). No banner is stored. `handle_new_user()` maps them correctly: display_name from `global_name`, discord_username from `full_name`, discord_id from `provider_id`.
- Discord scopes requested: `identify` and `email` (Supabase defaults). Consent screen confirms the app cannot read or send messages.
- Vercel env vars `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` are type Config (public values), Preview only for now; prod gets its own when the prod Supabase project exists. `NEXT_PUBLIC_` values are inlined at build time, so redeploy after changing them.
- Dev Supabase redirect allowlist: `https://signup-*-h3-foundry.vercel.app/**` and `http://localhost:3000/**`. Production will use exact URLs.

## Open questions

See `docs/HANDOFF.md` section 8. None resolved yet.

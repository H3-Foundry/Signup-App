# Phase 1 schema: review notes

## Revision 4 changes (2026-12-17)
- **DM block** on characters: `dm_blocked`, `dm_blocked_by` and `dm_blocked_at`. It is separate from `active`, so a player who reactivates a character does not lift the block. Only a DM of the character's campaign, or an admin, can set or lift it, through `set_character_dm_block()`. Players have no grant on these columns. `claim_seat` refuses a blocked character with `CHARACTER_BLOCKED`. This is schema only, as you asked; the interface doesn't need to show it. Two things to know:
  - The owner can read the block columns on their own character (players can read all of their own character's columns).
  - There is no reason field. Anything stored there would be visible to the player.
- **Former gap 6 fixed.** A campaign's default open time can land after a session starts, for example a 10:01 default for a morning game. A session insert in that case now fails with a clear `OPEN_TIME_AFTER_START` error that says what to do, instead of a raw check-constraint failure. The DM sets the open time explicitly for that session.
- **Why I found this:** the tests started failing today. They created sessions at "now + N days", and at 14:50 UTC that is 09:50 in New York, before the 10:01 default. The tests now use fixed 17:00 UTC start times so they don't depend on the time of day. This is a real case DMs would hit, not just a test problem.

## Applied to dev (2026-12-17)
- Applied to the dev project with Supabase's migration tool. The file was renamed to the version Supabase recorded (`20261217214759`), so the CLI sees it as already applied.
- Functions, policies, constraints, columns, views, triggers and the anon/authenticated grants are identical to the local test database (compared by checksum). The only difference: the platform gives `service_role` a few extra table rights (TRUNCATE, REFERENCES, TRIGGER) by default. That role is server-only.
- Smoke test: 41/41 cases passed on Postgres 17 with Supabase's real `auth` schema and roles; the test rolled back, leaving 0 users and 0 rows apart from the seeded lookup tables.
- Not tested on hosted: simultaneous claims (needs several connections; covered only by the local test).

### Advisor findings on dev
- **ERROR, security definer view (2):** `session_board`, `session_roster`. Deliberate: they are how the public reads rosters without being able to read `profiles` or `signups`, and they expose only fixed, non-sensitive columns. Removing the finding would mean splitting private columns (email, Discord id, note to DM) into separate tables. Owner decision 2026-12-17: accepted as is; revisit only if needed.
- **WARN, signed-in users can execute SECURITY DEFINER functions (6):** `claim_seat`, `cancel_signup`, `set_character_active`, `set_character_dm_block`, `attach_import_row`, `attach_pending_imports`. Deliberate: these are the API; each checks the caller inside. Tests confirm the checks.
- **INFO, unindexed foreign keys (13)** and **unused indexes (9, the database is empty):** no effect at this size. Can be added in a later small migration.
- **WARN, multiple permissive policies** on `sessions` SELECT for authenticated: minor cost; could be merged into one policy later.

## Revision 3 changes (owner decision, 2026-12-16)
- **Inactive applies to the character.** A character belongs to at most one campaign, so "inactive in that campaign" is the character's existing `active` flag. New columns `active_changed_by` and `active_changed_at` record who made the last change and when.
- **Reactivation:** a player can reactivate (or deactivate) their own characters at any time. That includes one a DM deactivated; the stamp shows who did it. An inactive character can't be used to sign up.
- **DMs can deactivate characters** in their own campaigns through `set_character_active()`. It changes only that one flag; DMs still can't rename or reassign players' characters. A DM of another campaign is refused.
- **DMs can now read** the characters (and their classes) in campaigns they run. Before this, only the owner and admins could.
- **Import:** a sheet status of `Inactive` now sets that character inactive and records nothing about the player. The other statuses still go on the player-campaign pair. This also means an Inactive row no longer conflicts with the same player's other rows.
- **Attendance stays with the player.** Participation status is on `campaign_players` (per player per campaign). The phase 4 attendance table is already keyed on session and player in HANDOFF, not character. Phase 1 counts no attendance yet.
- The `inactive` player status is kept, now described as "Player is expected to have abandoned the campaign." The ghost wording is removed.
- Discord **username** matching is now confirmed correct for your sheet.


Files:
- `supabase/migrations/20261217214759_phase1_schema.sql`: the schema as a migration.
- `supabase/tests/remote/smoke_test.sql`: 41 cases run on the hosted dev project inside one block that rolls itself back.
- `supabase/tests/local/run_tests.sh`: loads a stub of Supabase's `auth` schema (`auth_stub.sql`) and the migrations into a scratch local Postgres, then runs every test case. Each case states what it expects.

## Migration changes (2026-12-17)
- Internal helpers (`is_admin`, `is_campaign_staff`, ...), trigger functions and the import internals moved to a `private` schema. Supabase's Data API doesn't expose it, so these can't be called as API endpoints. The callable functions (`claim_seat`, `cancel_signup`, `set_character_active`, `set_character_dm_block`, `attach_import_row`, `attach_pending_imports`, `open_overlapping_sessions`) stay in `public`. Test results are identical to revision 4.
- Explicit grants for `service_role` added. Supabase stopped auto-granting new `public` tables to the API roles (changelog, 2026-04-28; default for new projects since 2026-05-30). The migration already granted `anon`/`authenticated` explicitly. Local tests pass identically both with the old auto-grants simulated and without them.

## Revision 2 changes (owner approved, 2026-12-15)
1. **Campaign types** are now a lookup table, `campaign_types`, instead of an enum. It is seeded with ongoing, sporadic, short_term, seasonal and one_shot. An admin adds a new type with one INSERT, and no migration is needed. `key` is the stable code. `label` is the text people see, and it is safe to rename.
2. **Multiclass:** the `characters.class` column is removed. A new table, `character_classes`, holds one row per class: position, class, current subclass and class level. **Total level is not stored.** It is the sum of the class levels, so it can't disagree with them. A deferred trigger caps the total at 20. The `character_summary` view shows `total_level` and a display string such as "Fighter 3 (Battle Master) / Rogue 2". Players can delete a class row to fix a mistake, but they still can't delete a character.
3. **Session level** is now two integers, `min_level` and `max_level`, each 1 to 20. Null means no limit, and a check constraint enforces min ≤ max. Nothing compares levels yet. The warning you described is for a later phase.
4. **Spreadsheet import:** the holding table `character_import` mirrors your sheet's columns. Each row is attached when its player first logs in. Manual attach and re-run functions for admins are listed below.
5. **Participation status:** there is a lookup table, `participation_statuses`, seeded with your 7 values and their descriptions. It is stored on a new table, `campaign_players`, with one row per player per campaign. It stores the value only, plus who set it and when. Nothing reads it for priority.

### Where participation status lives, and why
It is on the player-campaign pair because your definitions describe how often a *player* attends a *campaign*. Your sheet records it per character row. When two of a player's characters in the same campaign have different statuses (Inactive excepted, see revision 3), the import keeps the first row's status and puts a warning on the other row.

It is **not public**. Each player sees only their own status. Campaign DMs and admins see and set everyone's. Phase 2's `campaign_regulars` list may end up overlapping with this table. That is for the priority discussion. I haven't merged or built anything for it.

### How the import works
- An admin loads the sheet into `character_import`, for example with a CSV import in the Supabase dashboard. That table is admin-only.
- On a player's first login, pending rows whose Discord name matches that player's Discord **username** (exact match, case ignored) become characters, class rows and a participation status.
- `attach_pending_imports()` (admin only) re-runs matching for players who logged in before their rows were loaded.
- `attach_import_row(row, profile)` (admin only) attaches one row by hand, for example when a name didn't match.
- Problems never block a login. Tested: a forced failure inside the import still let the profile get created.
- Each row ends up `attached`, `attached` with warnings, `error` with a reason, or still `pending`. Errors: the campaign isn't found in the app, or a 2nd class has no level. Warnings: the sheet's total level doesn't match the sum of class levels, the status value isn't recognised, the 1st class level is blank (derived from the total), or the status conflicts with an earlier row for the same player and campaign.

**Matching caveat (important):** the Discord name is the only link between a sheet row and a login. Discord usernames can be changed and later reused by someone else, and display names aren't unique at all. A wrong match gives a character to the wrong player. A missed match only leaves the row pending. You confirmed the column holds usernames. One thing is still unverified:
- The username comes from a Supabase metadata key I haven't confirmed (gap 1 below). If that key is wrong, nothing auto-matches. That fails safe: the rows stay pending.

## What was tested
I ran `run_tests.sh` on PostgreSQL 16.15 with the stub auth schema, including Supabase-style default grants. **It has not been run on Supabase.** Every case gave its expected result. See `test_output.txt`.

Bugs the tests caught in this revision, now fixed:
- Import warnings were crashing the row because of an array-append mistake.

The tests from revision 1 still pass:
- RLS on every table.
- Table overlap.
- Default open times.
- All `claim_seat` refusals.
- The last-seat race.
- The same-player overlap race.
- 40 simultaneous claims on 6 seats: 6 confirmed, 34 SESSION_FULL, no deadlocks.

Revision 3 tests: the import sets an Inactive row's character inactive and records no player status from it. A DM deactivates a character in their campaign, and the stamp shows the DM. (The refusal of signups with an inactive character is tested in the claims section.) The owner reactivates it with a plain update. Another player and a DM of a different campaign are refused. The other DM can't read this campaign's characters. All earlier results are unchanged.

## Not verified / known gaps
1. **Discord metadata keys** in `handle_new_user()` (`custom_claims.global_name`, `full_name`, `name`, `provider_id`) are my best understanding, not confirmed. Check `raw_user_meta_data` after the first real login on dev. Import matching depends on these too.
2. Changing a session's times after signups does not re-check player overlaps.
3. Cancelling a session leaves its signups as they are.
4. Role changes (player to dm/admin) can only be made in the Supabase dashboard for now.
5. Players can't edit their note to the DM after signing up.
6. (Fixed in revision 4: a clear `OPEN_TIME_AFTER_START` error.) A DM still has to set the open time by hand for such sessions.
7. The overlap rule ignores sessions a player is DMing.
8. `session_board` and `session_roster` are owner-rights views on purpose, so Supabase's linter will flag them.
9. The roster shows `display_name`. When Discord gives no global name, that falls back to the Discord username, which is then publicly visible on rosters.
10. The import has no "undo". Reversing a wrong match means reassigning or deactivating the character by hand.
11. A DM's *deactivation* can still be undone by the player; the separate DM block (revision 4) is the one players can't lift.
12. Class names are free text, so "Fighter" and "fighter " count as different classes for the one-row-per-class rule. A lookup table of classes would fix that if you want it.

## Choices I made that you may want to change
- Session status: `draft` / `published` / `cancelled`.
- Venue `timezone` is required and has no default.
- Signups: cancelled rows are kept as history, with one *live* signup per player per session.
- Character names are unique per player per campaign, case-insensitive.
- Phase 1 enforces only `general_open_at`.
- DMs create campaigns and become their staff automatically. Only admins add co-DMs.
- A session's `campaign_id` can't be changed from the app.
- Only campaign DMs and admins set participation status. Players can't set their own.

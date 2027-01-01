# Handoff: D&D Session Signup App

**For:** Claude Code, working with the project owner
**Date:** 13 December 2026
**Source of truth for requirements:** the "D&D Signup App — Requirements Review" doc in the owner's Claude account. This file is a self-contained summary of it for building. If the two disagree, ask the owner.

---

## 1. Who you're working with

- The owner is the sole developer. This is their **first Claude Code project** and their first web app beyond Google Apps Script.
- They are technically strong: a B.S. in Electrical Engineering, a past software engineering role, and **solid SQL and relational database experience**. They are new to JavaScript/TypeScript, Next.js, Supabase, Vercel and Git workflows.
- **How to work with them:**
  - Explain what you're about to do and why, briefly, before doing it. Teach the workflow as you go.
  - Write SQL they can read. Let them review schema and migrations before they're applied.
  - Work in small steps with a commit after each one that works. Don't build several features in one pass.
  - Ask before anything destructive or hard to undo: dropping tables, force-pushing, deleting files, changing production settings.
  - Be direct about problems and uncertainty. If you're not sure something works, say so and test it.
  - Never commit secrets.

---

## 2. What we're building

A web app where players in a Discord D&D group reserve seats at weekly Sunday games. Regulars get early access, and seat caps fail gracefully.

- The group plays Sundays around 17:00 at a venue (currently The Broken Dice Guild).
- **Table 1** rotates through 4 campaigns, one per week. **Table 2** has one irregular campaign plus sporadic games and one-shots. Table 1 is the priority, but the design must expand to more tables and game types.
- A signup link is sent privately to regulars first, then posted later in the campaign's general Discord thread. Players can also go to the site directly.
- It replaces the current DM's existing app: a Netlify site on Google Sheets (its URL is in the owner's project files, not this public repo). **Keep its functionality; don't copy its design or code structure.** That app's repo isn't available yet. When it is, compare it against this file and flag anything missing.

---

## 3. Stack (decided)

| Area | Choice |
| --- | --- |
| Framework | Next.js (App Router, TypeScript) |
| Database and login | Supabase (Postgres, Auth with Discord as the provider, row-level security) |
| Hosting | Vercel. `main` = production; every branch gets a preview URL |
| Source control | GitHub. The repo is **public, owned by the owner's GitHub organization** (Vercel's free plan can't deploy private org repos). The Claude GitHub App is installed on the org |
| Where Claude works | A Claude Code **Project** with cloud threads that work on the GitHub repo, not a local folder |
| Email (future enhancement, not scheduled) | Resend, from a custom domain (not yet bought) |
| Domain and DNS | Cloudflare (domain not yet bought; use the Vercel URL until then) |
| Scheduled jobs | Supabase scheduled tasks (pg_cron) rather than Vercel cron |

Check current docs and free-tier limits for each service rather than relying on memory. They change often.

---

## 4. Rules that apply everywhere

1. **Mobile-first on every page.** Most players arrive from Discord on a phone.
2. **Permissions are enforced in the database** with row-level security, not only by hiding buttons.
3. **Every record has a generated ID.** Names never identify anything.
4. **Two Supabase projects: dev and prod.** Vercel preview and local builds use dev; production uses prod. Never test against real player data.
5. **Schema changes go in the repo as Supabase migration files.** Apply them to dev first, then prod.
6. **Secrets** (Supabase keys, Discord secrets, later Resend) live in Vercel's and Supabase's settings, and in `.env.local` (git-ignored) for any local run. **The repo is public, so anything committed is visible to anyone, forever, including in history.** Never commit keys, tokens, real player data or `.env` files. Only the Supabase *publishable* (anon) key may appear in client code, and only because row-level security protects the data.
6a. **Commit authorship:** on Vercel's free plan, deployments may be blocked unless the commit author is the Vercel account owner (the project owner). If a deploy fails with a message about the commit author lacking access, tell the owner rather than working around it.
7. **Seat claims are atomic.** Any action that takes a seat (signup, waitlist claim, last-hour claim, switching tables) goes through one Postgres function that checks and claims in a single transaction, so two people can't take the last seat.
8. **Public vs logged-in:** the session board, rosters (player first name and character) and recaps are **public without login**. Signing up, dropping out, joining a waitlist and messaging require login.
9. **Visual design:** inspired by the current DM's app's notice-board look (pinned parchment cards, campaign tags, seat dots) but original. The owner wants to settle the style before heavy UI work. Keep early UI simple and easy to restyle.

---

## 5. Data model (draft; review with the owner before writing migrations)

| Table | Key contents |
| --- | --- |
| `profiles` | 1:1 with `auth.users` (keyed on the auth user ID, **not** the Discord ID). Display name, Discord ID, Discord username, email, notification preference, site role (`player` / `dm` / `admin`) |
| `characters` | Owner (profile), name, species, class, optional campaign, `active` status. Players can add, rename and deactivate, **never delete** |
| `campaigns` | Name, type (`ongoing` / `sporadic` / `one_shot`), usual table, regular-rule N and M (nullable = use system default), default priority-open and general-open timing |
| `campaign_staff` | Campaign ↔ DM profiles (supports co-DMs) |
| `campaign_regulars` | Manual regulars list: campaign, player, optional expiry date |
| `bans` | Player, scope (`campaign`, `all_of_dm`, `global`), campaign or DM reference, set by, set at, reason |
| `game_tables` | Table 1, Table 2, … |
| `venues` | e.g. The Broken Dice Guild |
| `sessions` | Campaign, title (**defaults to the campaign name**, DM can edit), date, start time, end time, venue, table, DM (per session, for fill-ins), seat cap, level, description, status, priority-open time, general-open time, recap |
| `rotation` (later phase) | Repeating pattern used to generate upcoming sessions |
| `signups` | Session, player, character, status (`confirmed` / `waitlist` / `cancelled`), optional note to DM, timestamps |
| `waitlist_offers` (phase 2) | Signup, offered at, expires at, outcome |
| `attendance_sheets`, `attendance` | One sheet per marked session (or a past game day from before the app: campaign and date only), marked by, marked at. One row per player on it: came or didn't |

**Constraints to enforce:**
- One signup per player per session.
- A signup's character must belong to the signing player.
- Character names may repeat across players and campaigns. At most, one name per player per campaign.
- **No overlapping confirmed seats:** a player can't hold confirmed seats in two sessions whose time ranges overlap. Waitlist entries don't count. Session times and signups are in different tables, so enforce this in the seat-claim function (an exclusion constraint alone won't span both tables).
- Two sessions can't use the same table at overlapping times.
- Fixed status values (enums or check constraints) and timestamps on every row.
- Signups and attendance stay separate.

---

## 6. Phase 1: Foundation (build this first)

Goal: Table 1 can actually take signups. Nothing in later phases should be needed for this to be useful.

**Step 0. Pipeline proof (do this first):**
1. Scaffold a Next.js app (TypeScript, App Router) in the project's repo, on a branch, with a `.gitignore` that excludes `.env*` files. Open a pull request.
2. The owner connects the repo to Vercel (in Vercel's dashboard; walk them through it) and merges the pull request, so a "hello world" page goes live on a Vercel URL.
3. Show the owner how a branch produces a preview URL and a merge to `main` updates production.

**Step 1. Supabase and Discord login:**
- Create the dev Supabase project first (the owner may need to create the account; ask). Prod comes later.
- Set up Supabase Auth with Discord as the provider. Discord is the **only** login method in phase 1. Accounts are created through Discord.
- Add the Vercel preview URLs to Supabase's allowed redirect addresses (a wildcard pattern) so login works on preview deploys.
- Create the `profiles` row automatically on first login.

**Step 2. Schema and core features:**
- Migrations for the phase 1 tables: profiles, characters, campaigns, campaign_staff, game_tables, venues, sessions, signups.
- Row-level security on every table.
- DM/admin pages: create and edit campaigns and sessions (seat cap, times, venue, table, title, level, description). DMs edit only their own campaigns' sessions; admins edit everything.
- Public session board: cards with campaign, title, date and time, table, DM, venue, level, seats taken out of the cap, a full/seats-left indicator, description and roster. Filter by campaign.
- Logged-in signup: pick a session, **pick from saved active characters** (or create a new one inline), add an optional note to the DM, claim a seat through the atomic function.
- Full session: a clear message offering another session at an overlapping time, if one has seats. (The waitlist itself is phase 2.) **Offering another session wasn't built;** see "To evaluate" in section 7.
- Players can cancel their own signup.
- Profile page: display name, characters (add, rename, activate, deactivate).

**Phase 1 is done when:** a player can log in with Discord on a phone, see the board, sign up with a saved character, be refused cleanly when a session is full or overlaps a seat they hold, and cancel. A DM can create a session and change its cap. Admin-only and DM-only actions are blocked at the database level, not just hidden.

---

## 7. Later phases (don't build yet; design so they fit)

**Phase 2: Fairness** (closed 2026-12-31: everything below is built. Most of its database changes are on dev only; see "Production rollout" in `PROGRESS.md`. Where a later owner decision differs from this text, `PROGRESS.md` has the current rule. Two details are simpler than written: leaving the waitlist from a Discord message takes a link to the session's page and a confirmation, not one tap (built later, with the phase 3 buttons), and the notice that a held seat was withdrawn has no link; and the offer time limits are settings in the database with no page to edit them (to evaluate later, see below).)
- **Priority window:** regulars can sign up from a session's priority-open time; everyone else from its general-open time. Enforce by checking who the user is and the current time, never by the link alone. Example default: priority offered Thursday, general opens Sunday at 10:01 for a ~17:00 game. Campaigns set defaults; each session copies them, and the DM can edit them.
- **Regulars:** a player is a regular for a campaign if they're on its manual list and the entry hasn't expired, **or** they attended N of the campaign's last M sessions. N and M have a system default (3 of 4), which each campaign or single session can override. Unmarked sessions are left out of the calculation. No-shows count as not attending, with no other penalty.
- **Waitlist:**
  - Open seats are **offered**, not assigned automatically. The first player on the waitlist is notified with an exact deadline, e.g. "A seat has opened at Table 1. Claim it by 2:15 PM or it will be offered to the next player on the waitlist."
  - Offer time limits are settings: one before general signup opens (value TBD), and 1 hour after.
  - A player whose offer expires moves to the **bottom** of the waitlist, and offers keep cycling.
  - Every offer ends at its own deadline or at the cutoff, whichever is earlier. The cutoff is **1 hour before start** (a setting; the owner changed it from 2 hours on 2026-12-22).
  - After the cutoff it's a **free-for-all**: the whole waitlist is notified, and anyone, waitlisted or not, can claim the seat. First claim wins, through the atomic function.
  - A player offered a seat while holding an overlapping one must choose, with a double confirmation: take it (giving up the other seat, which goes to that session's waitlist, all in one transaction) or keep their current seat (leaving this waitlist). No response counts as keeping the current seat.
  - Late responses get a plain "this seat has gone to another player" message.
  - Every waitlist notification includes a one-tap "leave the waitlist" option.
  - Lowering a cap below current signups moves the latest signups to the waitlist and notifies them, after a warning to the DM.
- **Bans:** a DM's private list (visible only to that DM and admins), scoped to one campaign or all of that DM's campaigns, plus a global list that all DMs and admins can see. Banned players see a neutral "unable to sign up, please contact an admin."
- Campaign staff, so co-DMs and fill-in DMs work.
- The rotation table was moved out of this phase (owner, 2026-12-31); see "Later, phase not chosen yet" below.

**Phase 3: Notifications**
- **Discord only** (owner, 2026-12-31). Everything that needs email moved to a future enhancement, not scheduled; see "Future enhancement: email" below.
- Built early, in phase 2: messages about signup opening, waitlist seats and changed games, and the reminder to DMs 90 minutes before a game. Built in phase 3: a confirmation when a player signs up or joins a waitlist, and a reminder to players on game day.
- **Answer from Discord** (owner, 2026-12-23; first piece of this phase): "Take the seat" and "No thanks" buttons inside the waitlist message, so nobody has to sign in on the site. Needs a public endpoint that checks Discord's request signature. Discord allows one such endpoint per app, so dev and prod each need their own Discord app. The page per session stays as the fallback. **Built 2026-12-31**, for all four waitlist messages, with a one-tap "Leave the waitlist" where there is no seat to take; `PROGRESS.md` has the rules and where it is switched on.
- Discord DMs need a bot. There is no fallback for a player who blocks them: until there is email, players have to keep the bot unblocked, and choose what it sends them on their profile. **No role ping** (owner decision, 2027-01-01): the app will run on a Discord server the owner doesn't control, so it can't define roles or choose who has them.
- Optional channel posts of signups and seats left (owner, 2026-12-23: probably just one channel for everything; settle this against "per campaign" when building it): **off by default**, on per campaign, ideally one message per session edited in place. Built early, in phase 2 (2026-12-26): one post per game in one channel for all campaigns, edited in place; no switch per campaign.

**Phase 4: Attendance** (everything below is built; its attendance database changes are on dev only, see "Production rollout" in `PROGRESS.md`)
- **No in-app messaging between players and DMs** (owner, 2027-01-01): they message each other directly on Discord, where admins don't see it. Block and report went with it. Players' one-way notes to the DM stay. See "Later, phase not chosen yet" below.
- Attendance is marked by the session's DM or an admin. Alert if still unmarked (owner, 2027-01-01, replacing "two weeks after a session"): the DM after one and two weeks, admins after three. Built 2027-01-01; `PROGRESS.md` has the rules and where it is switched on.
- Session log: each campaign's page lists its past sessions with their recaps. **Marked attendance isn't shown to the public** (owner, 2027-01-01); a recap may name the players who were there. Revisit only if someone asks.

**Phase 5: Calendar**
- Month view colored by campaign, a list view on phones, filters, DMs click a day to create a session, and a calendar subscribe link (an iCal feed).

**Future enhancement: email** (owner, 2026-12-31; not scheduled, because it needs a domain the owner doesn't want to buy yet. Don't start any of it without the owner.)
- Profile preference: Discord DM, email, or both. Email addresses are verified before use.
- An email to the DM on each signup.
- Email as the fallback when a player blocks the bot's messages.
- Backup **email login, linked to an existing account only** (it can't create new accounts), for when Discord is down.

**Later, phase not chosen yet** (owner, 2026-12-31; ask the owner which phase before starting any of these)
- **Rotation table** that generates upcoming sessions from a repeating pattern. Moved here from phase 2; not built.
- **How people without Discord can join.** An open question, left unanswered on purpose because nobody needs it right now. Today Discord is the only way to get an account, and the backup email login (a future enhancement, not scheduled) is planned for existing accounts only, so the answer may change that plan.
- **In-app messages between players and DMs**, with block and report. Taken out of phase 4 (owner, 2027-01-01) and not planned. Only to be looked at again if people without Discord can join, since they couldn't use Discord messages.
- **Usability redesign of the site.** The pages work, but they need a fresh design that makes them easier to use, the campaign page's Regulars section included. It belongs with the page layout, manage page and visual style items in the parking lot in `PROGRESS.md`.

**Later:** game requests (players mark nights they'd play), themes, two-way email relay.

**To evaluate in a later phase: suggesting another session when one is full** (owner, 2026-12-29). Decide with the owner whether to build it at all, now that full sessions have a waitlist.
- Idea from phase 1: a player at a full session sees other sessions at an overlapping time that still have seats.
- Its database function, `open_overlapping_sessions()`, was never used and was removed in `20261230060000`. The original is in `20261217214759_phase1_schema.sql`.
- Don't restore it as it was. It ignored later rules: characters sign up only for their own campaign's sessions, bans, and signup opening times. A new version should list only sessions the player can join.

**To evaluate in a later phase: an admin page for the waitlist offer time limits** (owner, 2026-12-31). Not planned work: decide with the owner whether to build it at all.
- The limits are one set for the whole app, in the database table `waitlist_settings`. Changing one takes a database change.
- They should rarely change, and a page would add to an interface that needs simplifying. It's worth it only if the owner or the DMs find themselves adjusting them often.

**Final clean-up** (owner, 2026-12-29; once the planned features are built). No change to what people see.
- (Done early, in phase 3.) The long Discord message functions in the database (`advance_waitlist`, `send_signup_messages`) are split into short ones.
- Retire the older test script `supabase/tests/local/run_tests.sh`. `supabase/tests/run_all.sh`, which runs on every pull request, replaced it. First check that it covers every case the old script has, and keep `auth_stub.sql` if it is still used.
- Look again for repeated or needlessly complicated code, and for slow pages, as was done on 2026-12-29.

**User documentation** (owner, 2027-01-01; one of the last steps of the project, not started)
- Has to say that players must keep the bot unblocked, because Discord is the only way the app can reach them: a player who blocks it can miss a held waitlist seat or a cancelled game. They choose which messages they get under My notifications on their profile.

### Planned: archived characters and a state filter on the profile page

Added 2026-12-19 at the owner's request. **Planned, not scheduled. No schema or app change has been made for it.** Review the open questions below with the owner before writing a migration.

**Why:** characters can never be deleted, so in a group that runs for years the profile page fills up with old characters.

**What:**
- Characters get three states instead of today's two (`characters.active` true/false):
  - **Active**: in use. Can sign up (if not DM-blocked and the campaign's status allows signups).
  - **Deactivated**: not playing right now, may come back. This is today's `active = false`.
  - **Archived**: retired. Kept for history (rosters, recaps, attendance still name it), hidden by default.
- The profile page shows **one state at a time**, with a three-way toggle (Active / Deactivated / Archived), defaulting to Active, ideally with a count on each option. On a phone this is a segmented control at the top of the character list. The chosen state goes in the URL (for example `/profile?show=archived`) so links can land on it; the existing "Go to your profile" link from a session card (`?campaign=&from=`) should land on the tab that holds the character the player needs.
- Archiving never deletes anything.

**Likely schema shape (to review when built):** replace the `active` boolean with a status. For consistency with `campaign_statuses` (owner decision 2026-12-18), a `character_statuses` lookup table with an `allows_signups` column, the app checking that column, never a key. All changes go through one function (today's `set_character_active()`, renamed or extended). Places that read `active` today and would change: `claim_seat()` (the "character belongs to the caller and is active" check), `set_character_active()`, the sheet import (sheet "Inactive" maps to Deactivated), the `character_summary` view, and the profile page.

**How it fits the DM block and campaign-status rules (migration `20261218221020`):**
- The DM block stays a separate flag, not a fourth state. Archiving doesn't lift or hide a block; a blocked archived character still shows the block notice.
- Today a player may deactivate a blocked character but not reactivate it (`CHARACTER_BLOCKED`); DMs and admins can. The same rule applies to archive: a player may archive a blocked character but not bring it back to Active.
- A character's campaign is fixed, so archiving can't be used to move a blocked character elsewhere.
- Campaign status and character state stay independent. A campaign marked Completed does **not** archive its characters automatically, because a campaign's status can change back (for example Paused to Active).

**Current behaviour that matters here (checked in the migrations on 2026-12-19):**
- Deactivating a character does not cancel its confirmed signups. `set_character_active()` only flips the flag, and `claim_seat()` checks `active` only when a seat is taken. So a deactivated character can hold a seat in an upcoming session today.
- The name rule (`characters_owner_campaign_name_uq` on owner, campaign, lower(name)) covers every character whatever its state, so an archived character still holds its name in that campaign.

**Open questions (ask the owner):**
1. Can an archived character be restored? To Active, to Deactivated, or both? By the player, or only by a DM/admin?
2. Archiving (or deactivating) a character that holds a seat in an upcoming session: refuse until the player cancels, cancel the seat in the same transaction (subject to the cancel-locks-at-start rule), or allow it and keep the seat? Today deactivation keeps the seat.
3. Who can archive: only the owner, or also the campaign's DMs and admins (who can deactivate today)?
4. Should a blocked archived character be allowed back to Deactivated by the player? It gains no signup ability, so allowing it seems harmless.
5. Should archiving free the name for a new character in the same campaign? Today it wouldn't.
6. Completed campaigns: offer to archive their characters (a prompt or a bulk "archive all" action), or leave it to the player?
7. Should the DM/admin pages (still to build) get the same filter for a campaign's characters?
8. Labels: are "Deactivated" and "Archived" clear enough to players, or would "Not playing now" and "Retired" read better?

### Planned: Users tab (archive, ban, deletion)

Added 2026-12-22 at the owner's request. **Bans and archiving were built in phase 2** (2026-12-28; decisions in `PROGRESS.md`). There is still no delete in the app. The admin "Roles" tab was renamed **Users** (`/manage/users`) to hold this.

- Bans have their own tab under Manage. Questions 1 to 5 below are answered; question 6 is still open.
- **Global ban** (admins): a `bans` row keyed on the player's **Discord ID** as well as the profile, so deleting an account and signing in again doesn't escape it. `claim_seat()` refuses a banned player in the same transaction (neutral message: "unable to sign up, please contact an admin"). The phase 2 DM-scoped bans (one campaign, or all of a DM's campaigns) use the same table with a scope column.
- **Archive** (admins): hide a person who has stopped playing from lists and pickers without losing history (rosters, recaps, attendance still show them). Reversible. Archiving never deletes anything.
- **Delete: no hard delete in the app.** Signups reference the player without cascading (on purpose, so history can't vanish), and removing a Supabase login needs the server's secret key, which the app never holds. A real deletion (for example a request to remove someone's data) is a rare manual step in Supabase, following written steps: delete their signups, then their `auth.users` row, which cascades to profile, characters, character classes and campaign memberships. Rosters of past sessions lose that player.
- **Test resets on dev** (owner, 2026-12-22): testers sign in on the preview (dev database); afterwards the same manual steps reset them on dev, after the owner confirms the counts. Never on prod with real players.

Questions from the original plan (only 6 is still open):
1. Can an archived player still sign in? If they do, are they un-archived automatically, or do they see "contact an admin"?
2. Does archiving cancel their upcoming seats, refuse until they're cancelled, or leave them?
3. Should a ban also hide the player's characters from rosters, or only stop new signups?
4. Is a ban permanent until lifted, or can it have an end date?
5. Who sees the ban reason: admins only, or also DMs (the handoff says the global list is visible to all DMs)?
6. Should DMs see archived/banned status when picking co-DMs or fill-in DMs?

### Planned: recaps shown on an unfurled scroll (polish phase)

Added 2026-12-20 at the owner's request. **Planned for the polish phase, when the visual style is settled. Not scheduled; no code or assets exist for it.** Build it after the page layout and visual design work in PROGRESS.md's parking lot, because the scroll's look has to match that style.

**Goal:** when a player opens a recap (the "Recap" fold on the board's "Recent sessions" and on campaign pages, today a plain `<details>` in `src/app/PastSessionCard.tsx`), the recap is shown on an already unfurled parchment scroll: parchment behind the text, with a rolled edge or rod at the top and bottom. This is a static look; the fold opens as it does today.

**Stretch goal (owner, 2026-12-20):** animate the opening so the scroll visibly unrolls downward (the parchment grows from the top while the bottom rod slides down with its edge), and rolls back up on close. Only if the static look is done and time allows. Notes under "Stretch goal: the unroll animation" below.

**Cost:** no hosting, service or running cost. It is CSS in the browser, with no new library or service. The only extra download is the art, which should stay small (target: under about 200 KB for all scroll images together, as WebP).

**Effort:** low for the static look: mostly CSS backgrounds and borders around the existing recap text, once the art exists. The art is the main work.

**How to build the static look:**
- The recap text must stay real text (not part of an image), so it stays readable, selectable and searchable, and the fold must still open and close with a keyboard and a screen reader.
- The parchment repeats top to bottom behind the text, so a recap of any length fits without stretching the image. The top and bottom rods are separate images on the top and bottom edges.
- Long recaps (up to 10,000 characters) make a very tall scroll. Either let it be as tall as the text (simplest), or cap the height and let the text scroll inside. Decide with the owner when building. Inner scrolling on a phone can trap the page scroll, so test it on a real phone if chosen.
- Check text contrast on the parchment, especially on a phone in sunlight.

**Art (owner plans to generate it with an AI image model such as Google's Nano Banana / Gemini image models):**
- Needed pieces: (1) a parchment texture that tiles seamlessly top-to-bottom; (2) the rod or rolled edge with its end caps, as a separate image (the same image can serve top and bottom, flipped). The rod needs a transparent background.
- Google's image-generation docs (checked 2026-12-20) don't list transparent-background output, and users on Google's developer forum report that it doesn't produce real transparent PNGs. Plan on generating the rod on a plain solid background and removing the background afterwards (any background-removal tool), then checking the edges.
- Seamless tiling usually needs a fix-up: generate the texture, then check the join by stacking two copies, and patch the seam if it shows.
- Every Gemini-generated image carries an invisible SynthID watermark and Content Credentials metadata; the visible watermark in the Gemini app can be turned off in its settings (in most countries). None of this affects using the image on the site. Re-saving as WebP may strip the metadata; that's fine.
- Before shipping, check the image model's current terms of use for using its output on a website. As far as this note's author knows, purely AI-generated images generally can't be copyrighted in the US, so others could reuse them; that's a low concern for decorative art, but it is not legal advice.
- A pure-CSS fallback (gradients for parchment and rod) is possible and costs nothing, but looks plainer. It's a reasonable first version while the art is being made.

**Done when (static look):** an opened recap on an iPhone-sized screen shows the parchment, top and bottom rods, readable text with good contrast; a 10,000-character recap is fully readable; keyboard and screen-reader behaviour is unchanged.

**Stretch goal: the unroll animation** (check current browser support when building; these notes are from 2026-12):
- Effort: low to moderate on top of the static look. A basic version is a few hours; tuning the timing is where the effort goes.
- Animate only cheap properties (`transform`, `clip-path`, `opacity`, or `grid-template-rows` from `0fr` to `1fr`) so it runs smoothly on phones. Don't animate `height` with JavaScript measuring.
- Newer CSS (`::details-content`, `interpolate-size`) can animate a native `<details>` directly. Browser support for these was uneven when this was written; verify on Safari for iPhone before relying on them, or use a small client component with a button and `aria-expanded` instead of `<details>`.
- Respect the phone's "reduce motion" setting (`prefers-reduced-motion`): show the static scroll at once, no unroll.
- With long recaps, unroll only to a set height (or animate only the first part) so the motion stays short; roughly 0.4 to 0.8 seconds, so it never feels like waiting.
- Done when: smooth unroll and roll-up on an iPhone-sized screen with no stutter, and reduce-motion shows the static scroll instantly.

---

## 8. Open decisions (ask the owner; don't assume)

- Whether a returning player can bump a confirmed newer player (the current DM's app allows it until the Friday before). To be discussed with the DMs.
- Whether priority means early access only (the owner's view) or a seat held until a deadline (the current DM's view).
- Default open times. The owner proposes priority Thursday and general Sunday 10:01; the DMs may differ.
- The system default N and M for regulars.
- One name for "regulars" across the app.
- The current DM's developer access to GitHub and Vercel (they'll be a site admin either way).
- Visual style. Domain name.

---

## 9. Your first session

1. Read this file. Confirm you understand phase 1 and list anything unclear.
2. Commit this file to the repo as `docs/HANDOFF.md`, and create a short `CLAUDE.md` at the repo root that points to it and lists the rules in section 4. Every new thread reads `CLAUDE.md` when it starts.
3. Do Step 0 (pipeline proof) and stop when the hello-world page is live on Vercel. Show the owner the URL.
4. Propose the phase 1 schema as SQL for the owner to review **before** creating any migrations.
5. Keep a short `PROGRESS.md` in the repo: what's done, what's next, and decisions made. Update it at the end of each thread, so the next thread can pick up cleanly. When the owner makes a decision or corrects you, also save it to project memory.

**Cloud-thread notes:** cloud threads load the repo's `CLAUDE.md`, but not `.claude/settings.json` hooks, permission rules or `env`, so don't rely on those. Steps that need the owner's accounts (Vercel, Supabase, the Discord developer portal) are theirs to do: tell them exactly what to click and what value to paste where, and never ask them to paste secrets into the chat or the repo.

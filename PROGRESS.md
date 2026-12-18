# Progress

Update this at the end of every thread so the next one can pick up cleanly.

## Done

- 2026-12-13: Added `docs/HANDOFF.md` (requirements and plan), `CLAUDE.md` (rules for every thread) and this file.
- 2026-12-17: Phase 1, Step 0 done. Next.js scaffold merged (PR #1). The repo is connected to Vercel (Hobby, team `h3-foundry`, project `signup-app`). The branch preview and the production deploy of `main` both built and served the hello-world page.

- 2026-12-17: Dev Supabase project `signup-app-dev` created (org H3 Foundry, free plan, us-east-1, Postgres 17). Phase 1 migration applied as version `20261217214759`; schema verified identical to the local test database; 41-case smoke test (`supabase/tests/remote/smoke_test.sql`) passed and rolled back. No prod project yet.

## In progress

- Step 1 (PR #5): Discord login on dev. Vercel Preview env vars `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` set as type Config (public values; Vercel's default Secret type warns on `NEXT_PUBLIC_` names). Awaiting a real sign-in test.

## Next

1. Step 1: Discord login on the dev project; verify the Discord metadata keys used by `private.handle_new_user()`.
2. Optional small migration: indexes for the unindexed foreign keys the advisor lists (`docs/schema-review-notes.md`).

## Decisions

- 2026-12-17: Supabase advisor "security definer view" findings on `session_board`/`session_roster` accepted by the owner; move private columns to separate tables later only if needed.
- 2026-12-17: Phase 1 schema reviewed as a draft through 4 revisions, then written as one migration. Notes, gaps and choices: `docs/schema-review-notes.md`. Local tests: `supabase/tests/local/run_tests.sh` (plain Postgres with an auth stub, not Supabase).
- Supabase CLI config is `supabase/config.jsonc` (CLI 3.x). Internal SQL functions live in schema `private`, not exposed by the Data API.

- Stack, rules and phase plan as in `docs/HANDOFF.md` sections 3 and 4.
- Step 0 scaffold (PR #1): Next.js 16.5.1, App Router, TypeScript, `src/` directory, ESLint. No Tailwind until the visual style is settled.
- 2026-12-17: No personal names in the public repo. Refer to people by role ("the owner", "the current DM"). The original handoff with names stays in the owner's private project files.

- 2026-12-17: `vercel.json` pins `"framework": "nextjs"`, because the project was imported before the app existed and Vercel picked the "Other" preset (build failed with `STATIC_BUILD_NO_OUT_DIR`). The dashboard preset has also been set to Next.js.
- Vercel only builds pushes made after the repo is connected. To get a preview for an older branch, push a new commit to it.

## Open questions

See `docs/HANDOFF.md` section 8. None resolved yet.

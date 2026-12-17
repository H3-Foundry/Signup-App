# CLAUDE.md

Discord-based signup app for weekly D&D sessions. Requirements, stack, data model and phase plan are in [docs/HANDOFF.md](docs/HANDOFF.md). Read it before starting work. Current status and decisions are in [PROGRESS.md](PROGRESS.md).

@AGENTS.md

## Working with the owner

- Explain what you're about to do and why before doing it. The owner is new to JS/TS, Next.js, Supabase, Vercel and Git workflows, but strong in SQL.
- Small steps, one commit per working step. Don't build several features in one pass.
- Let them review schema and migrations before they're applied.
- Ask before anything destructive or hard to undo (dropping tables, force-pushing, deleting files, production settings).
- Be direct about problems and uncertainty. If unsure something works, say so and test it.
- Check current docs and free-tier limits rather than relying on memory.
- At the end of each thread, update PROGRESS.md (done, next, decisions).

## Rules that apply everywhere

1. **Mobile-first on every page.** Most players arrive from Discord on a phone.
2. **Permissions are enforced in the database** with row-level security, not only by hiding buttons.
3. **Every record has a generated ID.** Names never identify anything.
4. **Two Supabase projects: dev and prod.** Vercel preview and local builds use dev; production uses prod. Never test against real player data.
5. **Schema changes go in the repo as Supabase migration files.** Apply to dev first, then prod.
6. **Secrets** (Supabase keys, Discord secrets, later Resend) live in Vercel's and Supabase's settings, and in `.env.local` (git-ignored) for local runs. **The repo is public: anything committed is visible forever, including in history.** Never commit keys, tokens, real player data or `.env` files. Only the Supabase *publishable* (anon) key may appear in client code, and only because RLS protects the data.
   - **Commit authorship:** on Vercel's free plan, deploys may be blocked unless the commit author is the Vercel account owner (the project owner). If a deploy fails with a commit-author access message, tell the owner rather than working around it.
7. **Seat claims are atomic.** Every action that takes a seat (signup, waitlist claim, last-two-hours claim, switching tables) goes through one Postgres function that checks and claims in a single transaction.
8. **Public vs logged-in:** session board, rosters (player first name and character) and recaps are public without login. Signing up, dropping out, joining a waitlist and messaging require login.
9. **Visual design:** inspired by the current DM's app's notice-board look (pinned parchment cards, campaign tags, seat dots) but original. Style isn't settled yet, so keep early UI simple and easy to restyle.

## Cloud-thread notes

- Cloud threads load this file but not `.claude/settings.json` hooks, permissions or `env`. Don't rely on those.
- Steps needing the owner's accounts (Vercel, Supabase, Discord developer portal) are theirs to do. Tell them exactly what to click and what to paste where. Never ask them to paste secrets into chat or the repo.

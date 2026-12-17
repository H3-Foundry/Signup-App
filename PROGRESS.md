# Progress

Update this at the end of every thread so the next one can pick up cleanly.

## Done

- 2026-12-13: Added `docs/HANDOFF.md` (requirements and plan), `CLAUDE.md` (rules for every thread) and this file.
- 2026-12-17: Phase 1, Step 0 done. Next.js scaffold merged (PR #1). The repo is connected to Vercel (Hobby, team `h3-foundry`, project `signup-app`). The branch preview and the production deploy of `main` both built and served the hello-world page.

## Next

1. Propose the phase 1 schema as SQL for the owner to review, before any migration files.

## Decisions

- Stack, rules and phase plan as in `docs/HANDOFF.md` sections 3 and 4.
- Step 0 scaffold (PR #1): Next.js 16.5.1, App Router, TypeScript, `src/` directory, ESLint. No Tailwind until the visual style is settled.
- 2026-12-17: No personal names in the public repo. Refer to people by role ("the owner", "the current DM"). The original handoff with names stays in the owner's private project files.

- 2026-12-17: `vercel.json` pins `"framework": "nextjs"`, because the project was imported before the app existed and Vercel picked the "Other" preset (build failed with `STATIC_BUILD_NO_OUT_DIR`). The dashboard preset has also been set to Next.js.
- Vercel only builds pushes made after the repo is connected. To get a preview for an older branch, push a new commit to it.

## Open questions

See `docs/HANDOFF.md` section 8. None resolved yet.

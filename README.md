# Signup-App

Seat signups for the group's weekly Sunday D&D sessions, with Discord login.

Built with Next.js (App Router, TypeScript), Supabase and Vercel. See
[docs/HANDOFF.md](docs/HANDOFF.md) for the requirements and
[PROGRESS.md](PROGRESS.md) for current status.

## Run locally

```bash
npm install
npm run dev
```

Then open http://localhost:3000. Secrets go in `.env.local`, which git ignores.
Never commit keys: this repository is public.

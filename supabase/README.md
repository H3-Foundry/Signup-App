# Supabase

This directory holds the local configuration for your Supabase project, along with the migrations, functions, and seed data you add over time. Commit it to version control, but leave out local CLI state such as `.temp/` and any file with secrets, like `functions/.env`.

Run `supabase --help` to see what the CLI can do, or read the [local development guide](https://supabase.com/docs/guides/local-development).

[Supabase](https://supabase.com) is an open source Postgres development platform.

## Discord messages: one-time setup per project (dev, then prod)

Messages are queued in `public.discord_messages` and sent by the Edge Function `send-discord-messages` (`functions/send-discord-messages/`). The migration `20261222210000_discord_messages.sql` explains the flow. The migration alone sends nothing; each project also needs:

1. The secret `DISCORD_BOT_TOKEN` in Supabase, under Edge Functions > Secrets. Set by the owner. Never in the repo or chat.
2. The function deployed with JWT checks off (`supabase/config.jsonc` says so).
3. The project's address, once: `insert into private.settings (key, value) values ('project_url', 'https://<project ref>.supabase.co');`

4. For waitlist offers (migration `20261222230000_waitlist_offers.sql`), the site's address, once: `insert into private.settings (key, value) values ('site_url', 'https://<site>');`. It becomes the link in the messages. With migration `20261223171000_session_page_links.sql`, links open `/sessions/<id>`, so that site must already have the page.
5. For the channel post (migration `20261226240000_channel_posts.sql`), the channel, once: `insert into private.settings (key, value) values ('discord_channel_id', '<channel id>');` (the last number in the channel's link). The bot needs **View Channels** and **Send Messages** there and nothing else: use `permissions=3072` in the link below instead of 0, or have the server owner grant the two for that channel. Set it only when posts should start; games already open by then aren't posted.

The bot can only message people who share a Discord server with it. Add it with `https://discord.com/oauth2/authorize?client_id=<application id>&scope=bot&permissions=0`; whoever opens the link needs Manage Server there. If the `bot` scope is missing, Discord still says "added" but no bot joins, and messages fail with `discord_50278`. The bot always shows as offline, which is normal.

Tests: `node --test functions/send-discord-messages/sender.test.ts` (fake Discord), `tests/remote/discord_messages_test.sql` and `tests/remote/channel_posts_test.sql`.

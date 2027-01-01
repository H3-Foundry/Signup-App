# Supabase

This directory holds the local configuration for your Supabase project, along with the migrations, functions, and seed data you add over time. Commit it to version control, but leave out local CLI state such as `.temp/` and any file with secrets, like `functions/.env`.

Run `supabase --help` to see what the CLI can do, or read the [local development guide](https://supabase.com/docs/guides/local-development).

[Supabase](https://supabase.com) is an open source Postgres development platform.

## Discord messages: one-time setup per project (dev, then prod)

Messages are queued in `public.discord_messages` and sent by the Edge Function `send-discord-messages` (`functions/send-discord-messages/`). The migration `20261222210000_discord_messages.sql` explains the flow. The migration alone sends nothing; each project also needs:

1. The secret `DISCORD_BOT_TOKEN` in Supabase, under Edge Functions > Secrets. Set by the owner. Never in the repo or chat.
2. The function deployed with JWT checks off, under a long random name instead of the folder's name, different in each project. Never write that name in the repo, a pull request or a log. `supabase functions deploy` would use the folder's name, so don't use it for this one.
3. The project's address, once: `insert into private.settings (key, value) values ('project_url', 'https://<project ref>.supabase.co');` and the function's name: `insert into private.settings (key, value) values ('sender_name', '<name>');` (migration `20261231210000_sender_address.sql`). To move the sender: deploy it under a new name, update the row, check that a test message arrives, then delete the old function in the Supabase dashboard.

4. For waitlist offers (migration `20261222230000_waitlist_offers.sql`), the site's address, once: `insert into private.settings (key, value) values ('site_url', 'https://<site>');`. It becomes the link in the messages. With migration `20261223171000_session_page_links.sql`, links open `/sessions/<id>`, so that site must already have the page.
5. For the channel post (migration `20261226240000_channel_posts.sql`), the channel, once: `insert into private.settings (key, value) values ('discord_channel_id', '<channel id>');` (the last number in the channel's link). The bot needs **View Channel** and **Send Messages** there and nothing else. Keep `permissions=0` in the link below and allow those two on that channel only, in the channel's own permissions: anything granted on the bot's role applies in every channel. The bot also gets whatever @everyone may do, so to keep it out of the other channels, deny it **View Channel** on their categories (and on channels that have no category or aren't synced to it). Set the channel only when posts should start; games already open by then aren't posted.

6. For the buttons in the waitlist messages (migrations `20261231230000_discord_buttons.sql` and `20261231233000_button_spacing.sql`), in this order. Until the last step, messages go out without buttons.
   1. Deploy the Edge Function in `functions/discord-buttons/` with JWT checks off, under its own long random name, like the sender. Only Discord is told this name; the database doesn't need it.
   2. The owner copies the **Public Key** from the Discord application (General Information) into the secret `DISCORD_PUBLIC_KEY` in Supabase, under Edge Functions > Secrets. Use the application the bot belongs to.
   3. The owner pastes the function's address, `https://<project ref>.supabase.co/functions/v1/<name>`, into **Interactions Endpoint URL** on the same Discord page and saves. Discord tests it first, and refuses to save if step 1 or 2 is wrong.
   4. Deploy the current sender (`functions/send-discord-messages/`, same name as before). An older one ignores the buttons.
   5. `insert into private.settings (key, value) values ('discord_buttons', 'on');`

   The "Sign up" buttons (migration `20261231235500_signup_buttons.sql`) use the same setup. If `discord-buttons` was deployed before that migration existed, deploy its new version under the same name first: the old one refuses these taps.

   Migration `20270101190000_turn_off_line_last.sql` puts text below the buttons. Deploy the new versions of both functions, under the same names, BEFORE applying it: with an older sender, Discord refuses every message with buttons.

   Migration `20270101200000_game_reminders.sql` adds the button "I can't make it". Deploy the new version of `discord-buttons` BEFORE applying it: the old one refuses a tap on it.

   To stop sending buttons, delete that row. If Discord's checks of the address ever fail, it removes the address and emails the application's owner: taps then fail, but the links in the messages still work.

The bot can only message people who share a Discord server with it. Add it with `https://discord.com/oauth2/authorize?client_id=<application id>&scope=bot&permissions=0`; whoever opens the link needs Manage Server there. If the `bot` scope is missing, Discord still says "added" but no bot joins, and messages fail with `discord_50278`. The bot always shows as offline, which is normal.

## Failure alerts: an outside checker

With migration `20261230070000_failure_alerts.sql`, admins get Discord alerts and a page at Manage > Status. Neither can report that the site, the database, the timer or the bot is down. For that, point a free uptime checker at `https://<site>/health`: it answers 200 while all of those work, else 503. It reveals nothing about what is wrong.

Tests: `node --test functions/send-discord-messages/sender.test.ts` (fake Discord), `node --test functions/discord-buttons/taps.test.ts`, `tests/remote/discord_buttons_test.sql`, `tests/remote/signup_buttons_test.sql`, `tests/remote/discord_messages_test.sql` and `tests/remote/channel_posts_test.sql`.

## Production rollout

Checked 2026-12-27: prod has the migrations up to `20261222220000`, except `20261222210000`. Everything else in `migrations/` is on dev only. Needs the owner's go-ahead at the time.

Before:

1. The group's server owner has agreed, and the **production** bot (its own Discord app, not dev's) is in the group's server.
2. The owner has set `DISCORD_BOT_TOKEN` in the prod project to that bot's token.
3. `main` is deployed to the live site, so the pages the messages link to exist.

Then, in this order:

1. List prod's applied migrations again, and apply every missing file **in file order**, starting with `20261222210000`. Order matters: later files replace functions from earlier ones. After each one, set its version in `supabase_migrations.schema_migrations` to the number in the file name. Right after the first one, add `site_url` (the live site's address) to `private.settings`, as above, so no message is written without its link.
2. Deploy the Edge Function in `functions/send-discord-messages/` under its own random name (JWT checks off), and add `sender_name` to `private.settings`.
3. Add `project_url` to `private.settings`: from then on, messages go out. Leave `discord_channel_id` out until channel posts should start. Then set up the buttons (step 6 of the one-time setup above), with the **production** bot's own application.
4. Compare the functions and permissions with dev. The files in `tests/remote/` are for dev; don't run them against real player data without the owner's OK.
5. The owner sends themselves a test message from their profile on the live site.

Past attendance and characters were loaded on dev only. Prod's import will be curated by the owner, not copied from dev.

-- =============================================================================
-- Discord messages: a queue in the database, sent by an Edge Function
-- =============================================================================
-- Owner decision 2026-12-22: Discord messages are built before the waitlist's
-- timed offers, so nobody loses an offer they were never told about.
--
-- How a message travels:
--   1. Something in the database (today: a test message; later: a waitlist
--      offer) calls private.queue_discord_message(). The row is written in the
--      same transaction as the thing it announces, so there is never a message
--      about something that rolled back, or an offer without its message.
--   2. Every minute a scheduled job checks for due messages. If there are any,
--      it calls the Edge Function "send-discord-messages".
--   3. The function takes a batch with claim_discord_messages(), sends each one
--      as the bot, and records the result with finish_discord_message().
--
-- The bot's token is only in the Edge Function's secrets. It is never in the
-- database or the repo.
--
-- States: pending -> sending -> sent
--                            -> pending again (temporary problem; retried)
--                            -> failed (can't be delivered, or 5 tries used)
--         pending -> expired (its deadline passed before it was sent)
-- =============================================================================

-- ---- 1. The queue --------------------------------------------------------------
create table public.discord_messages (
  id              uuid primary key default gen_random_uuid(),
  profile_id      uuid not null references public.profiles (id) on delete cascade,
  kind            text not null check (kind ~ '^[a-z][a-z0-9_]*$'),   -- 'test'; later 'waitlist_offer', ...
  body            text not null check (length(btrim(body)) between 1 and 2000),  -- Discord's limit is 2000
  state           text not null default 'pending'
                  check (state in ('pending', 'sending', 'sent', 'failed', 'expired')),
  expires_at      timestamptz,               -- don't send after this; null = no deadline
  next_attempt_at timestamptz not null default now(),
  attempts        smallint not null default 0,
  last_error      text,                      -- short code, e.g. 'discord_50007'
  sent_at         timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check ((state = 'sent') = (sent_at is not null))
);
-- What the sender looks for every minute.
create index discord_messages_due on public.discord_messages (next_attempt_at)
  where (state in ('pending', 'sending'));
-- A player's own latest messages (and the foreign key).
create index discord_messages_profile on public.discord_messages (profile_id, created_at desc);

create trigger set_updated_at before update on public.discord_messages
  for each row execute function private.set_updated_at();

-- Players read their own messages (to see whether a test arrived); admins read
-- all, to spot people the bot can't reach. Nobody writes to it directly.
alter table public.discord_messages enable row level security;
revoke all on public.discord_messages from public, anon, authenticated;
grant select on public.discord_messages to authenticated;
grant select, insert, update, delete on public.discord_messages to service_role;
create policy "discord_messages: own or admin read" on public.discord_messages
  for select to authenticated
  using (profile_id = (select auth.uid()) or (select private.is_admin()));

-- ---- 2. Queue a message (internal; called by other database functions) ---------
create function private.queue_discord_message(
  p_profile_id uuid,
  p_kind       text,
  p_body       text,
  p_expires_at timestamptz default null
)
returns uuid
language sql
security definer
set search_path = ''
as $$
  insert into public.discord_messages (profile_id, kind, body, expires_at)
  values (p_profile_id, p_kind, p_body, p_expires_at)
  returning id;
$$;
revoke execute on function private.queue_discord_message(uuid, text, text, timestamptz)
  from public, anon, authenticated;

-- ---- 3. "Send me a test message" -------------------------------------------------
-- Any signed-in player, only to themselves. One a minute and five an hour, so
-- the button can't be used to flood Discord with requests from our bot.
-- Error codes: NOT_LOGGED_IN, NO_DISCORD_ID, TEST_TOO_SOON
create function public.send_test_discord_message()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_discord text;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  -- Locking the profile makes two quick taps wait for each other.
  select discord_id into v_discord from public.profiles where id = v_uid for update;
  if not found then
    raise exception 'NOT_LOGGED_IN' using detail = 'no profile row';
  end if;
  if v_discord is null then
    raise exception 'NO_DISCORD_ID';
  end if;

  if exists (select 1 from public.discord_messages
             where profile_id = v_uid and kind = 'test'
               and created_at > now() - interval '1 minute')
     or (select count(*) from public.discord_messages
         where profile_id = v_uid and kind = 'test'
           and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'TEST_TOO_SOON';
  end if;

  return private.queue_discord_message(
    v_uid, 'test',
    'This is a test from the D&D session signup app. Messages from the app will reach you here.',
    now() + interval '1 hour');
end;
$$;
revoke execute on function public.send_test_discord_message() from public, anon;
grant  execute on function public.send_test_discord_message() to authenticated, service_role;

-- ---- 4. The sender's two calls (service_role only) --------------------------------
-- Take a batch. Each taken message is reserved for 5 minutes; if the sender
-- dies half way, the message becomes due again after that. "skip locked" lets
-- two senders run at once without taking the same message.
create function public.claim_discord_messages(p_limit integer default 10)
returns table (id uuid, discord_id text, body text, attempt smallint)
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Too late to be useful: never send an offer whose deadline has passed.
  update public.discord_messages m
  set state = 'expired'
  where m.state in ('pending', 'sending')
    and m.next_attempt_at <= now()
    and m.expires_at <= now();

  -- Out of tries (only reached when a sender died on the last one).
  update public.discord_messages m
  set state = 'failed', last_error = coalesce(m.last_error, 'no_result')
  where m.state = 'sending' and m.next_attempt_at <= now() and m.attempts >= 5;

  -- Nobody to send it to.
  update public.discord_messages m
  set state = 'failed', last_error = 'no_discord_id'
  from public.profiles p
  where p.id = m.profile_id and p.discord_id is null
    and m.state in ('pending', 'sending') and m.next_attempt_at <= now();

  return query
  with due as (
    select m.id
    from public.discord_messages m
    where m.state in ('pending', 'sending') and m.next_attempt_at <= now()
    order by m.next_attempt_at, m.created_at
    limit greatest(1, least(p_limit, 50))
    for update skip locked
  )
  update public.discord_messages m
  set state = 'sending',
      attempts = m.attempts + 1,
      next_attempt_at = now() + interval '5 minutes'
  from due, public.profiles p
  where m.id = due.id and p.id = m.profile_id
  returning m.id, p.discord_id, m.body, m.attempts;
end;
$$;

-- Record a result. p_attempt must match, so a slow sender whose reservation
-- ran out can't overwrite the result of the one that took over.
create function public.finish_discord_message(
  p_id                  uuid,
  p_attempt             smallint,
  p_outcome             text,                  -- 'sent' | 'retry' | 'failed'
  p_error               text default null,
  p_retry_after_seconds integer default null   -- Discord's own wait time, if it gave one
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_outcome is null or p_outcome not in ('sent', 'retry', 'failed') then
    raise exception 'BAD_OUTCOME';
  end if;
  update public.discord_messages
  set state = case
        when p_outcome = 'sent' then 'sent'
        when p_outcome = 'retry' and attempts < 5 then 'pending'
        else 'failed' end,
      sent_at = case when p_outcome = 'sent' then now() end,
      last_error = case when p_outcome = 'sent' then null else left(p_error, 200) end,
      -- Wait 1, 2, 4, 8 minutes, or longer if Discord asks for longer.
      next_attempt_at = case when p_outcome = 'retry'
        then now() + greatest(make_interval(mins => (2 ^ (attempts - 1))::int),
                              make_interval(secs => coalesce(p_retry_after_seconds, 0)))
        else next_attempt_at end
  where id = p_id and state = 'sending' and attempts = p_attempt;
  return found;
end;
$$;

revoke execute on function public.claim_discord_messages(integer) from public, anon, authenticated;
revoke execute on function public.finish_discord_message(uuid, smallint, text, text, integer)
  from public, anon, authenticated;
grant execute on function public.claim_discord_messages(integer) to service_role;
grant execute on function public.finish_discord_message(uuid, smallint, text, text, integer)
  to service_role;

-- ---- 5. The timer -------------------------------------------------------------------
-- Each project's own web address differs between dev and prod, so it is a row
-- set once per project after this migration, not part of the file:
--   insert into private.settings (key, value)
--   values ('project_url', 'https://<project ref>.supabase.co');
-- Until that row exists the timer does nothing.
create table private.settings (
  key        text primary key,
  value      text not null,
  updated_at timestamptz not null default now()
);
alter table private.settings enable row level security;
revoke all on private.settings from public, anon, authenticated;
create trigger set_updated_at before update on private.settings
  for each row execute function private.set_updated_at();

create function private.kick_discord_sender()
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_url text;
begin
  -- Quiet minutes cost nothing: only call the function when something is due.
  if not exists (select 1 from public.discord_messages
                 where state in ('pending', 'sending') and next_attempt_at <= now()) then
    return;
  end if;
  select value into v_url from private.settings where key = 'project_url';
  if v_url is null then
    return;
  end if;
  perform net.http_post(
    url := v_url || '/functions/v1/send-discord-messages',
    body := '{}'::jsonb,
    timeout_milliseconds := 5000);
end;
$$;
revoke execute on function private.kick_discord_sender() from public, anon, authenticated;

-- pg_cron and pg_net exist on Supabase but not on the plain Postgres used by
-- the local tests, so this part is skipped there.
do $do$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron')
     and exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_cron with schema pg_catalog;
    create extension if not exists pg_net with schema extensions;  -- its functions are in "net"
    perform cron.schedule('send-discord-messages', '* * * * *',
                          'select private.kick_discord_sender()');
    -- pg_cron keeps a log row for every run and never cleans it up.
    perform cron.schedule('clean-cron-log', '15 9 * * *',
      $sql$delete from cron.job_run_details where end_time < now() - interval '7 days'$sql$);
  else
    raise notice 'pg_cron/pg_net not available: timer not scheduled';
  end if;
end
$do$;

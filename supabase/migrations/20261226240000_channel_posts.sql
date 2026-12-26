-- =============================================================================
-- A post in the group's Discord channel when a game's signup opens to everyone
-- =============================================================================
-- Owner decisions, 2026-12-25 and 26:
--   * one post per game, in one channel for all campaigns, when signup opens to
--     everyone: normally the day of the game, or at the regulars' time if
--     nobody counts as a regular;
--   * also when the table is already full: it then offers the waitlist;
--   * the bot edits its post as seats fill or open and when the game is
--     cancelled or moved. No separate message about that (maybe later);
--   * it never pings anyone.
--
-- How it works: a row in private.channel_posts holds the text the post should
-- have (body) and the text Discord has (sent_body). Once a minute
-- private.refresh_channel_posts() adds rows for games that just opened and
-- rewrites the texts. Where the two differ, the Edge Function
-- "send-discord-messages" posts or edits.
--
-- The channel is a setting per project, like the bot itself. Without it nothing
-- is posted, and games that open meanwhile aren't posted afterwards either:
--   insert into private.settings (key, value) values ('discord_channel_id', '...');
-- The bot needs View Channel and Send Messages there, nothing else.
--
-- Deploy the function's new version too; the old one ignores these posts.
-- Needs 20261226210000_signup_messages.

create table private.channel_posts (
  id                 uuid primary key default gen_random_uuid(),
  session_id         uuid not null references public.sessions (id) on delete cascade,
  game_date          date not null,          -- moved to another date = a new post
  channel_id         text,
  skipped            boolean not null default false,  -- never posted, and never will be
  body               text check (length(body) <= 2000),
  sent_body          text,                   -- what Discord shows; null = not posted yet
  sending_body       text,                   -- what the sender took last
  discord_message_id text,
  state              text not null default 'idle' check (state in ('idle', 'sending', 'failed')),
  next_attempt_at    timestamptz not null default now(),
  attempts           smallint not null default 0,
  last_error         text,
  created_at         timestamptz not null default now(),
  unique (session_id, game_date),
  check (skipped or (channel_id is not null and body is not null))
);
alter table private.channel_posts enable row level security;
revoke all on private.channel_posts from public, anon, authenticated;

-- ---- 1. The text ------------------------------------------------------------------
-- Names are typed by DMs: show them as typed, not as Discord formatting.
create function private.discord_plain(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(p_text, '([\\*_~`|<>#\[\]()])', '\\\1', 'g');
$$;

-- Can anyone sign up (or join the waitlist) now? The regulars' time counts when
-- nobody qualifies as a regular.
create function private.open_to_everyone(s public.sessions)
returns boolean
language sql
stable
set search_path = ''
as $$
  select s.status = 'published' and s.starts_at > now()
    and exists (select 1 from public.campaigns c
                join public.campaign_statuses cs on cs.id = c.status_id
                where c.id = s.campaign_id and cs.allows_signups)
    and (s.general_open_at is null or s.general_open_at <= now()
         or (s.priority_open_at <= now()
             and (select r.nobody_qualifies from private.regular_status(s.id, null) r)));
$$;

create function private.channel_post_body(s public.sessions, p_game_date date)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_tz       text;
  v_campaign text;
  v_local    timestamp;
  v_title    text := private.discord_plain(s.title);
  v_when     text;
  v_where    text;   -- "Campaign, " unless the title already says it
  v_free     int;
begin
  select v.timezone into strict v_tz from public.venues v where v.id = s.venue_id;
  select c.name into strict v_campaign from public.campaigns c where c.id = s.campaign_id;
  v_local := s.starts_at at time zone v_tz;
  v_when  := to_char(v_local, 'FMDy, Mon FMDD, FMHH12:MI AM');
  v_where := case when v_campaign = s.title then '' else private.discord_plain(v_campaign) || ', ' end;

  if s.status = 'cancelled' then
    return '**Cancelled: "' || v_title || E'"**\n'
      || v_where || to_char(p_game_date, 'FMDy, Mon FMDD');
  end if;
  if v_local::date <> p_game_date then
    return '**Moved: "' || v_title || E'"**\n'
      || v_where || 'now ' || v_when || ' (was ' || to_char(p_game_date, 'FMDy, Mon FMDD') || E')\n'
      || private.session_link(s.id, 'Details');
  end if;
  if not private.open_to_everyone(s) then
    return '**Signup is closed: "' || v_title || E'"**\n' || v_where || v_when;
  end if;

  v_free := s.seat_cap
    - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
    - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open');
  return '**Signup is open to everyone: "' || v_title || E'"**\n' || v_where || v_when || E'\n'
    || case when v_free > 0
         then v_free || ' of ' || s.seat_cap || case when s.seat_cap = 1 then ' seat' else ' seats' end
              || E' left\n' || private.session_link(s.id, 'Sign up')
         else E'The table is full, but you can join the waitlist\n'
              || private.session_link(s.id, 'Join the waitlist')
       end;
end;
$$;

-- ---- 2. Once a minute ---------------------------------------------------------------
create function private.refresh_channel_posts()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  s         public.sessions;
  v_channel text := (select value from private.settings where key = 'discord_channel_id');
  v_body    text;
begin
  if not pg_try_advisory_xact_lock(hashtext('private.refresh_channel_posts')) then
    return;
  end if;

  -- Games that just opened. In the quiet hours they wait for the morning,
  -- unless the game would be over by then.
  for x in
    select ss.id, v.timezone as tz, (ss.starts_at at time zone v.timezone)::date as game_date
    from public.sessions ss
    join public.venues v on v.id = ss.venue_id
    where ss.status = 'published' and ss.starts_at > now()
      and least(ss.priority_open_at, coalesce(ss.general_open_at, now())) <= now()
      and not exists (select 1 from private.channel_posts p
                      where p.session_id = ss.id
                        and p.game_date = (ss.starts_at at time zone v.timezone)::date)
  loop
    select * into strict s from public.sessions where id = x.id;
    continue when not private.open_to_everyone(s);
    if v_channel is null then
      insert into private.channel_posts (session_id, game_date, skipped) values (s.id, x.game_date, true);
    elsif private.waitlist_send_time(now(), s.starts_at, x.tz) <= now() then
      insert into private.channel_posts (session_id, game_date, channel_id, body)
      values (s.id, x.game_date, v_channel, private.channel_post_body(s, x.game_date));
    end if;
  end loop;

  -- Texts, until the day after the game (the last change says signup closed).
  for x in
    select p.id, p.session_id, p.game_date, p.body, p.discord_message_id, p.state
    from private.channel_posts p
    where not p.skipped and p.game_date >= (now() at time zone 'UTC')::date - 1
  loop
    select * into s from public.sessions where id = x.session_id;
    v_body := private.channel_post_body(s, x.game_date);
    continue when v_body = x.body;
    if x.discord_message_id is null and x.state <> 'sending'
       and v_body not like '**Signup is open to everyone:%' then
      -- Cancelled, moved or started before it was ever posted.
      update private.channel_posts set skipped = true where id = x.id;
      continue;
    end if;
    -- A new text gets new tries, unless somebody deleted the post.
    update private.channel_posts p
    set body = v_body,
        attempts = case when p.state = 'failed' then 0 else p.attempts end,
        next_attempt_at = case when p.state = 'failed' then now() else p.next_attempt_at end,
        state = case when p.state = 'failed' then 'idle' else p.state end
    where p.id = x.id and p.last_error is distinct from 'discord_10008';
  end loop;
end;
$$;

-- ---- 3. The sender's two calls (service_role only) ------------------------------------
-- As claim_discord_messages(): reserved for 5 minutes, 5 tries.
create function public.claim_channel_posts(p_limit integer default 5)
returns table (id uuid, channel_id text, discord_message_id text, body text, attempt smallint)
language plpgsql
security definer
set search_path = ''
as $$
begin
  update private.channel_posts p
  set state = 'failed', last_error = coalesce(p.last_error, 'no_result')
  where p.state = 'sending' and p.next_attempt_at <= now() and p.attempts >= 5;

  return query
  with due as (
    select p.id
    from private.channel_posts p
    where not p.skipped and p.state <> 'failed' and p.next_attempt_at <= now()
      and p.body is distinct from p.sent_body
    order by p.next_attempt_at, p.created_at
    limit greatest(1, least(p_limit, 20))
    for update skip locked
  )
  update private.channel_posts p
  set state = 'sending', sending_body = p.body, attempts = p.attempts + 1,
      next_attempt_at = now() + interval '5 minutes'
  from due
  where p.id = due.id
  returning p.id, p.channel_id, p.discord_message_id, p.body, p.attempts;
end;
$$;

create function public.finish_channel_post(
  p_id                  uuid,
  p_attempt             smallint,
  p_outcome             text,                  -- 'sent' | 'retry' | 'failed'
  p_error               text default null,
  p_retry_after_seconds integer default null,
  p_discord_message_id  text default null      -- the new post's id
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
  update private.channel_posts p
  set state = case when p_outcome = 'sent' or (p_outcome = 'retry' and p.attempts < 5)
                   then 'idle' else 'failed' end,
      sent_body = case when p_outcome = 'sent' then p.sending_body else p.sent_body end,
      discord_message_id = coalesce(p.discord_message_id, p_discord_message_id),
      attempts = case when p_outcome = 'sent' then 0 else p.attempts end,
      last_error = case when p_outcome = 'sent' then null else left(p_error, 200) end,
      next_attempt_at = case when p_outcome = 'retry'
        then now() + greatest(make_interval(mins => (2 ^ (p.attempts - 1))::int),
                              make_interval(secs => coalesce(p_retry_after_seconds, 0)))
        else now() end
  where p.id = p_id and p.state = 'sending' and p.attempts = p_attempt;
  return found;
end;
$$;

-- Same as before, and also when a post is due.
create or replace function private.kick_discord_sender()
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_url text;
begin
  -- Quiet minutes cost nothing: only call the function when something is due.
  if not exists (select 1 from public.discord_messages
                 where state in ('pending', 'sending') and next_attempt_at <= now())
     and not exists (select 1 from private.channel_posts
                     where not skipped and state <> 'failed' and next_attempt_at <= now()
                       and body is distinct from sent_body) then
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

revoke execute on function
  private.discord_plain(text),
  private.open_to_everyone(public.sessions),
  private.channel_post_body(public.sessions, date),
  private.refresh_channel_posts(),
  public.claim_channel_posts(integer),
  public.finish_channel_post(uuid, smallint, text, text, integer, text)
  from public, anon, authenticated;
grant execute on function
  public.claim_channel_posts(integer),
  public.finish_channel_post(uuid, smallint, text, text, integer, text)
  to service_role;

-- No channel is set yet, so this marks every game that is already open as not
-- to be posted.
do $do$ begin perform private.refresh_channel_posts(); end $do$;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('channel-posts', '* * * * *', 'select private.refresh_channel_posts()');
  else
    raise notice 'pg_cron not installed: channel post timer not scheduled';
  end if;
end
$do$;

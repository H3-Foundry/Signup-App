-- =============================================================================
-- Failure alerts and a status page for admins (owner decisions, 2026-12-29)
--
--   * App problems only: a timed job that fails or stopped, messages that stay
--     stuck or fail, channel posts Discord refuses, a bot that can't work.
--     A player the bot can't reach is listed on the status page, with no alert.
--   * Every admin gets a Discord message, with a switch: notify_problems.
--   * One message when a problem starts, one a day while it lasts, one when
--     it's over. Quiet from 10 PM to 9 AM, unless the admin has "Message me
--     between 10 PM and 9 AM too" on. A problem that comes and goes within the
--     quiet hours is only on the status page.
--   * An alert can't get out when the bot, the sender, the timer or the
--     database is down. app_alive() is for a checker outside the app.
--
-- What changes in existing code: advance_all_waitlists() notes its failures
-- (they only went to the database log), and drop_unwanted_messages() knows the
-- new switch.
--
-- A new timed job must be added to private.minute_jobs().
-- Needs 20261230060000.
-- =============================================================================

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles
  add column notify_problems boolean not null default true;
grant update (notify_problems) on public.profiles to authenticated;

-- Same as in 20261228235500, plus problems.
create or replace function private.drop_unwanted_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages
  set state = 'expired'
  where profile_id = new.id and state = 'pending'
    and ((not new.notify_openings and kind in ('signup_opening', 'signup_reminder', 'signup_dm'))
         or (not new.notify_seats and kind like 'waitlist%')
         or (not new.notify_reminders and kind in ('dm_reminder', 'dm_roster_change'))
         or (not new.notify_new_users and kind = 'new_user')
         or (not new.notify_problems and kind = 'app_problem'));
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_reminders, notify_new_users, notify_problems
  on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_new_users and not new.notify_new_users)
        or (old.notify_problems and not new.notify_problems))
  execute function private.drop_unwanted_messages();

-- ---- 2. What is remembered ------------------------------------------------------------
-- Waitlists that failed in the every-minute job; removed when it works again.
create table private.waitlist_errors (
  session_id uuid primary key references public.sessions (id) on delete cascade,
  error      text not null,
  fails      int not null default 1,          -- in a row
  failed_at  timestamptz not null default now()
);
-- Every problem seen in the last week.
create table private.app_problems (
  key        text primary key,
  label      text not null,
  detail     text,
  first_seen timestamptz not null default now(),
  last_seen  timestamptz not null default now()
);
-- Which admin was told about which problem, and when last.
create table private.app_problems_told (
  key        text not null references private.app_problems (key) on delete cascade,
  profile_id uuid not null references public.profiles (id) on delete cascade,
  told_at    timestamptz not null default now(),
  primary key (key, profile_id)
);
create index on private.app_problems_told (profile_id);
alter table private.waitlist_errors   enable row level security;
alter table private.app_problems      enable row level security;
alter table private.app_problems_told enable row level security;
revoke all on private.waitlist_errors, private.app_problems, private.app_problems_told
  from public, anon, authenticated;

-- Same as in 20261222230000, except that failures are counted and noted.
create or replace function private.advance_all_waitlists()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in
    select s.id from public.sessions s
    where (s.status = 'published' and s.starts_at > now()
           and exists (select 1 from public.signups su
                       where su.session_id = s.id and su.status = 'waitlist'))
       or exists (select 1 from public.waitlist_offers o
                  where o.session_id = s.id and o.outcome = 'open')
    order by s.id
  loop
    begin
      perform 1 from public.sessions where id = v_id for update skip locked;
      if found then
        perform private.advance_waitlist(v_id);
        delete from private.waitlist_errors where session_id = v_id;
      end if;
    exception when others then
      raise warning 'advance_waitlist failed for session %: %', v_id, sqlerrm;
      insert into private.waitlist_errors as e (session_id, error) values (v_id, left(sqlerrm, 500))
      on conflict (session_id) do update
        set error = excluded.error, fails = e.fails + 1, failed_at = now();
    end;
  end loop;
  -- Send what was just queued now, not at the next minute.
  perform private.kick_discord_sender();
end;
$$;

-- ---- 3. What is wrong right now -----------------------------------------------------------
create function private.minute_jobs()
returns table (jobname text, label text, max_gap interval)
language sql
immutable
set search_path = ''
as $$
  values ('send-discord-messages', 'sending Discord messages', interval '5 minutes'),
         ('advance-waitlists',     'moving the waitlists along', interval '5 minutes'),
         ('signup-messages',       'announcing when signup opens', interval '5 minutes'),
         ('channel-posts',         'the channel posts', interval '5 minutes'),
         ('dm-reminders',          'reminding DMs before a session', interval '5 minutes'),
         ('check-app',             'checking for problems', interval '15 minutes');
$$;

-- blocks_alerts: while this lasts, a Discord alert probably can't get out.
create function private.find_problems()
returns table (key text, label text, detail text, blocks_alerts boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- Timed jobs. pg_cron doesn't exist on the plain Postgres of some tests.
  if to_regclass('cron.job') is not null then
    -- The newest 300 runs are about 50 minutes; reading them is quick.
    return query execute $q$
      with recent as (
        select r.jobid, r.status, r.return_message, r.start_time, r.runid
        from cron.job_run_details r order by r.runid desc limit 300
      ), jobs as (
        select m.jobname, m.label, m.max_gap, j.jobid, coalesce(j.active, false) as active,
               (select max(r.start_time) from recent r where r.jobid = j.jobid) as last_run
        from private.minute_jobs() m left join cron.job j on j.jobname = m.jobname
      )
      select 'job_stopped:' || j.jobname,
             'A timed job has stopped: ' || j.label,
             case when j.jobid is null then 'The job is missing.'
                  when not j.active then 'The job is switched off.'
                  else 'No recent run.' end,
             j.jobname in ('send-discord-messages', 'check-app')
      from jobs j
      where not j.active or j.last_run is null or j.last_run < now() - j.max_gap
      union all
      -- Three failures in a row: one can be bad luck.
      select 'job_failed:' || j.jobname,
             'A timed job keeps failing: ' || j.label,
             left(x.message, 500),
             j.jobname in ('send-discord-messages', 'check-app')
      from jobs j
      cross join lateral (
        select count(*) filter (where l.status = 'failed') as failed,
               (array_agg(l.return_message order by l.runid desc))[1] as message
        from (select * from recent r where r.jobid = j.jobid and r.status in ('succeeded', 'failed')
              order by r.runid desc limit 3) l
      ) x
      where j.active and x.failed = 3
    $q$;
  end if;

  return query
  select 'waitlist:' || e.session_id, 'A waitlist is stuck: ' || s.title, e.error, false
  from private.waitlist_errors e join public.sessions s on s.id = e.session_id
  where e.fails >= 3 and e.failed_at > now() - interval '10 minutes';

  -- Due for a while, but nobody picked them up.
  return query
  select 'messages_stuck', 'Discord messages aren''t being sent',
         x.n || ' waiting since ' || to_char(x.since at time zone private.home_timezone(), 'FMMon FMDD, FMHH12:MI AM'),
         true
  from (select count(*) as n, min(d.due) as since from (
          select m.next_attempt_at as due from public.discord_messages m
          where m.state in ('pending', 'sending') and m.next_attempt_at < now() - interval '10 minutes'
          union all
          select p.next_attempt_at from private.channel_posts p
          where not p.skipped and p.state <> 'failed' and p.body is distinct from p.sent_body
            and p.next_attempt_at < now() - interval '10 minutes') d) x
  where x.n > 0;

  -- The bot itself: a refused token, or no longer in the server (several
  -- players at once "share no server" with it). Over once a message arrives.
  return query
  select 'bot_refused', 'Discord doesn''t accept the bot', 'Wrong or withdrawn bot token (discord_bad_token)', true
  where exists (
    select 1 from public.discord_messages m
    where m.last_error = 'discord_bad_token' and m.updated_at > now() - interval '1 day'
      and not exists (select 1 from public.discord_messages ok where ok.sent_at > m.updated_at));
  return query
  select 'bot_out', 'The bot may have been removed from the Discord server',
         x.n || ' players share no server with it (discord_50278)', true
  from (select count(distinct m.profile_id) as n from public.discord_messages m
        where m.state = 'failed' and m.last_error = 'discord_50278'
          and m.updated_at > now() - interval '1 day'
          and not exists (select 1 from public.discord_messages ok where ok.sent_at > m.updated_at)) x
  where x.n >= 3;

  -- Other failures. What a player can only fix themselves isn't one.
  return query
  select 'messages_failing', 'Discord messages are failing',
         count(*) || ' in the last day: ' || string_agg(distinct coalesce(m.last_error, 'unknown'), ', '), false
  from public.discord_messages m
  where m.updated_at > now() - interval '1 day'
    and (m.state = 'failed' or (m.state in ('pending', 'sending') and m.attempts >= 3))
    and coalesce(m.last_error, 'unknown') not in
        ('discord_10013', 'discord_50007', 'discord_50278', 'discord_bad_token', 'no_discord_id')
  having count(*) > 0;

  -- 10008: somebody deleted the post in Discord.
  return query
  select 'post:' || p.id, 'The channel post for a game failed: ' || s.title, p.last_error, false
  from private.channel_posts p join public.sessions s on s.id = p.session_id
  where not p.skipped and p.state = 'failed' and s.starts_at > now()
    and p.last_error is distinct from 'discord_10008';
end;
$$;

-- ---- 4. Every five minutes -------------------------------------------------------------------
create function private.check_app()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- Gone for this long before it counts as over, so a problem that comes and
  -- goes doesn't send a message each time.
  c_over  constant interval := '30 minutes';
  v_site  text := (select rtrim(value, '/') from private.settings where key = 'site_url');
  v_quiet boolean := private.waitlist_send_time(now(), 'infinity', private.home_timezone()) > now();
  a       record;
  v_new   text;
  v_over  text;
begin
  insert into private.app_problems as p (key, label, detail)
  select f.key, f.label, f.detail from private.find_problems() f
  on conflict (key) do update
    set label = excluded.label, detail = excluded.detail, last_seen = now(),
        first_seen = case when p.last_seen < now() - c_over then now() else p.first_seen end;
  delete from private.app_problems where last_seen < now() - interval '7 days';

  -- Someone who doesn't want them now starts afresh if they turn them on later.
  delete from private.app_problems_told t using public.profiles p
  where p.id = t.profile_id and not (p.role = 'admin' and p.notify_problems);

  for a in
    select p.id from public.profiles p
    where p.role = 'admin' and p.notify_problems and (p.waitlist_overnight or not v_quiet)
  loop
    select string_agg('- ' || private.discord_plain(p.label)
                      || ' (since <t:' || floor(extract(epoch from p.first_seen))::bigint || ':f>)',
                      E'\n' order by p.first_seen, p.key)
      into v_new
    from private.app_problems p
    left join private.app_problems_told t on t.key = p.key and t.profile_id = a.id
    where p.last_seen = now()
      and (t.key is null or t.told_at <= now() - interval '1 day');

    select string_agg('- ' || private.discord_plain(p.label), E'\n' order by p.key) into v_over
    from private.app_problems p
    join private.app_problems_told t on t.key = p.key and t.profile_id = a.id
    where p.last_seen < now() - c_over;

    continue when v_new is null and v_over is null;

    perform private.queue_discord_message(a.id, 'app_problem',
      left(concat_ws(E'\n\n',
        E'**Something in the signup app isn''t working:**\n' || v_new,
        E'**Working again:**\n' || v_over), 1700)
      || coalesce(E'\n\nDetails: <' || v_site || '/manage/status>', '')
      || E'\nYou can turn these messages off on your profile.',
      now() + interval '1 day');

    insert into private.app_problems_told as t (key, profile_id)
    select p.key, a.id from private.app_problems p where p.last_seen = now()
    on conflict (key, profile_id) do update
      set told_at = now() where t.told_at <= now() - interval '1 day';
    delete from private.app_problems_told t using private.app_problems p
    where p.key = t.key and t.profile_id = a.id and p.last_seen < now() - c_over;
  end loop;
end;
$$;

-- ---- 5. The status page (admins) and the outside checker -----------------------------------------
-- Looks now, not at the last check, so it also works when the timer is dead.
-- ended_at null = still going on. Others get no rows.
create function public.list_app_problems()
returns table (key text, label text, detail text, since timestamptz, ended_at timestamptz, timezone text)
language sql stable security definer
set search_path = ''
as $$
  with found as (select f.* from private.find_problems() f where (select private.is_admin()))
  select f.key, f.label, f.detail,
         case when p.last_seen > now() - interval '30 minutes' then p.first_seen end, null::timestamptz,
         private.home_timezone()
  from found f left join private.app_problems p on p.key = f.key
  union all
  select p.key, p.label, p.detail, p.first_seen, p.last_seen, private.home_timezone()
  from private.app_problems p
  where (select private.is_admin()) and not exists (select 1 from found f where f.key = p.key)
  order by 5 desc nulls first, 4, 1;
$$;

-- Players whose latest message the bot couldn't deliver, for a reason only
-- they can fix.
create function public.list_unreachable_players()
returns table (profile_id uuid, player_name text, reason text, failed_at timestamptz, timezone text)
language sql stable security definer
set search_path = ''
as $$
  select p.id, p.display_name, x.last_error, x.updated_at, private.home_timezone()
  from public.profiles p
  cross join lateral (
    select m.state, m.last_error, m.updated_at from public.discord_messages m
    where m.profile_id = p.id and m.state in ('sent', 'failed')
    order by m.updated_at desc limit 1) x
  where (select private.is_admin()) and p.archived_at is null and x.state = 'failed'
    and x.last_error in ('discord_10013', 'discord_50007', 'discord_50278', 'no_discord_id')
  order by x.updated_at desc;
$$;

-- Can alerts get out? One yes or no, for anyone: it says nothing about what
-- is wrong. The page /health turns it into an answer an outside checker reads.
create function public.app_alive()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select not exists (select 1 from private.find_problems() f where f.blocks_alerts);
$$;

revoke execute on function
  private.minute_jobs(), private.find_problems(), private.check_app()
  from public, anon, authenticated;
revoke execute on function public.list_app_problems(), public.list_unreachable_players() from public, anon;
grant execute on function public.list_app_problems(), public.list_unreachable_players()
  to authenticated, service_role;
revoke execute on function public.app_alive() from public;
grant execute on function public.app_alive() to anon, authenticated, service_role;

-- ---- 6. The timer ------------------------------------------------------------------------------------
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('check-app', '*/5 * * * *', 'select private.check_app()');
  else
    raise notice 'pg_cron not installed: problem check not scheduled';
  end if;
end
$do$;

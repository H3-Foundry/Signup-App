-- =============================================================================
-- Limits on messages, and a longest session (owner decisions, 2026-12-30)
--   1. Names and titles in Discord messages: one line, and no links.
--   2. An open seat shortly before the game is announced at most once every 10
--      minutes per session. Messages not sent yet are dropped once it's taken.
--   3. At most 5 notes an hour from one player about one session.
--   4. A character moved again before the player was told: one message.
--   5. A session lasts 24 hours at most, as in the app's form.
--   6. Someone who is no longer an admin or DM doesn't get messages for one
--      that were still waiting.
--   7. Failed test messages don't count as "the bot was removed".
-- Needs 20261230070000.
-- =============================================================================

-- ---- 1. Names and titles in messages -------------------------------------------------
-- From 20261226240000. New: line breaks and other control characters become a
-- space, and an invisible character after "https:" keeps Discord from making a
-- link. Links the app writes itself don't go through here.
create or replace function private.discord_plain(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(
    replace(
      regexp_replace(p_text, '[\u0001-\u001f\u007f-\u009f\u2028\u2029]+', ' ', 'g'),
      '://', ':' || chr(8203) || '//'),
    '([\\*_~`|<>#\[\]()])', '\\\1', 'g');
$$;

-- ---- 2. Open seats after the cutoff -----------------------------------------------------
alter table private.waitlist_announcements
  add column told_at  timestamptz,                    -- when people were last told
  add column messages uuid[] not null default '{}';   -- the messages about it

-- From 20261230050000. Changed: only part d.
create or replace function private.advance_waitlist(p_session_id uuid, p_actor uuid default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c          public.waitlist_settings;
  s          public.sessions;
  v_tz       text;
  v_cutoff   timestamptz;
  v_deadline timestamptz;
  v_free     int;
  v_told     int;
  v_title    text;
  v_message  uuid;
  v_sole     boolean;
  v_released int;
  v_clash    text;
  v_told_at  timestamptz;
  v_messages uuid[];
  v_new      uuid[];
  v_dropped  int;
  r          record;
begin
  select * into strict c from public.waitlist_settings;
  select * into s from public.sessions where id = p_session_id;
  if not found then
    return;
  end if;

  -- Cancelled, back to draft, or started: nothing left to offer.
  if s.status <> 'published' or now() >= s.starts_at then
    perform private.close_waitlist_offer(o.signup_id, 'closed')
    from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'open';
    perform private.drop_seated_message(o.signup_id)
    from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'seated';
    return;
  end if;

  select timezone into strict v_tz from public.venues where id = s.venue_id;
  v_cutoff := s.starts_at - make_interval(mins => c.cutoff_minutes);
  v_title := '"' || private.discord_plain(s.title) || '" ('
          || to_char(s.starts_at at time zone v_tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';

  -- The game was moved earlier: offers end earlier too.
  update public.waitlist_offers set expires_at = v_cutoff
  where session_id = s.id and outcome = 'open' and expires_at > v_cutoff;

  -- a. The offer's message can't be delivered: skip them for this seat. They
  --    keep their place in line. Not the caller: they're here right now.
  perform private.close_waitlist_offer(o.signup_id, 'unreachable')
  from public.waitlist_offers o
  join public.signups su on su.id = o.signup_id
  join public.discord_messages m on m.id = o.message_id
  where o.session_id = s.id and o.outcome = 'open' and m.state = 'failed'
    and su.player_id is distinct from p_actor;

  --    No answer in time: to the bottom of the line.
  for r in
    select o.signup_id from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'open' and o.expires_at <= now()
    order by o.expires_at, o.offered_at
  loop
    perform private.close_waitlist_offer(r.signup_id, 'expired');
    update public.signups
    set waitlist_rank = (select max(waitlist_rank) + 1 from public.signups
                         where session_id = s.id and status = 'waitlist')
    where id = r.signup_id;
  end loop;

  select s.seat_cap
       - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
       - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open')
  into v_free;

  -- b. The DM lowered the cap below what is promised: withdraw the newest
  --    offers. Those players keep their place in line.
  for r in
    select o.signup_id, su.player_id
    from public.waitlist_offers o join public.signups su on su.id = o.signup_id
    where o.session_id = s.id and o.outcome = 'open'
    order by o.offered_at desc, su.waitlist_rank desc
    limit greatest(-v_free, 0)
  loop
    perform private.close_waitlist_offer(r.signup_id, 'closed');
    perform private.queue_waitlist_message(r.player_id, 'waitlist_withdrawn',
      'The seat held for you in ' || v_title || ' is no longer available: the DM reduced the '
      || 'number of seats. You keep your place on the waitlist.', s.starts_at, v_tz);
    v_free := v_free + 1;
  end loop;

  -- A released seat that was taken, or that the DM removed, is used up.
  update private.waitlist_released
  set seats = least(seats, greatest(v_free, 0))
  where session_id = s.id
  returning seats into v_released;
  v_released := coalesce(v_released, 0);

  -- Nobody can sign up yet. (least() ignores a null priority time.)
  if s.general_open_at is not null and now() < least(s.priority_open_at, s.general_open_at) then
    return;
  end if;

  if now() + make_interval(mins => c.min_offer_minutes) <= v_cutoff then
    -- c. Hold each free seat for the next eligible person in line. Someone
    --    whose character can't sign up right now is skipped, not removed.
    delete from private.waitlist_announcements where session_id = s.id;
    v_free := v_free - v_released;

    -- Someone with an open offer who has since turned automatic seating on,
    -- or no longer has a seat at the same time, is seated.
    for r in
      select su.id
      from public.waitlist_offers o
      join public.signups su on su.id = o.signup_id
      join public.characters ch on ch.id = su.character_id
      join public.campaigns ca on ca.id = s.campaign_id
      join public.campaign_statuses cs on cs.id = ca.status_id
      where o.session_id = s.id and o.outcome = 'open'
        and su.player_id is distinct from p_actor
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
        and cs.allows_signups
    loop
      perform private.seat_automatically(r.id, s, v_tz, v_title);
    end loop;

    while v_free > 0 loop
      select su.id, su.player_id into r
      from public.signups su
      join public.characters ch on ch.id = su.character_id
      join public.campaigns ca on ca.id = s.campaign_id
      join public.campaign_statuses cs on cs.id = ca.status_id
      where su.session_id = s.id and su.status = 'waitlist'
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
        and cs.allows_signups
        and not exists (select 1 from public.waitlist_offers o
                        where o.signup_id = su.id and o.outcome = 'open')
        and not private.skipped_for_now(su.id)
      order by su.waitlist_rank
      limit 1;
      exit when not found;

      -- Nobody else to offer it to: whoever was skipped doesn't count.
      select count(*) = 1 into v_sole from public.signups w
      where w.session_id = s.id and w.status = 'waitlist'
        and not private.skipped_for_now(w.id);

      -- The only person waiting, and they already let an offer for this seat
      -- run out (nobody has been seated since): open it to anyone.
      if v_sole and exists (
        select 1 from (select o.outcome, o.closed_at from public.waitlist_offers o
                       where o.signup_id = r.id
                       order by o.offered_at desc, o.closed_at desc limit 1) last
        where last.outcome = 'expired'
          and not exists (select 1 from public.signups su
                          where su.session_id = s.id and su.confirmed_at > last.closed_at)
      ) then
        insert into private.waitlist_released (session_id, seats)
        values (s.id, v_released + v_free)
        on conflict (session_id) do update set seats = excluded.seats;
        exit;
      end if;

      if r.player_id is distinct from p_actor
         and private.seat_automatically(r.id, s, v_tz, v_title) then
        v_free := v_free - 1;
        continue;
      end if;

      v_clash := private.discord_plain(private.clashing_seat(r.player_id, s));
      v_deadline := private.offer_deadline(now(), s.starts_at, v_tz);
      v_message := private.queue_waitlist_message(r.player_id, 'waitlist_offer',
        'A seat has opened in ' || v_title || E'.\n'
        || 'It''s held for you until **'
        || to_char(v_deadline at time zone v_tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
        || '** (<t:' || extract(epoch from v_deadline)::bigint || E':R>).\n'
        || case when v_clash is null then '' else
             'You already have a seat in "' || v_clash || '" at that time, so you need to choose. '
             || E'Taking this seat gives up that one.\n' end
        || case when v_sole and v_clash is not null then
             'If you don''t answer by then, you stay in "' || v_clash
             || E'" and this seat opens to anyone.\n'
           when v_sole then
             E'If you don''t answer by then, the seat opens to anyone.\n'
           else
             'If you don''t answer by then, it''s offered to the next person and you move to the '
             || E'bottom of the waitlist.\n' end
        || private.session_link(s.id, 'Take it or leave the waitlist'),
        v_deadline, v_tz);
      insert into public.waitlist_offers (signup_id, session_id, expires_at, message_id)
      values (r.id, s.id, v_deadline, v_message);
      v_free := v_free - 1;
    end loop;
  else
    -- d. Past the cutoff: tell everyone waiting, once per opened seat, and at
    --    most once every 10 minutes per session.
    select seats, told_at, messages into v_told, v_told_at, v_messages
    from private.waitlist_announcements where session_id = s.id;
    v_told := coalesce(v_told, 0);
    v_messages := coalesce(v_messages, '{}');

    -- Taken again: whoever wasn't told yet doesn't need to hear about it.
    if v_free <= 0 and cardinality(v_messages) > 0 then
      update public.discord_messages set state = 'expired'
      where id = any (v_messages) and state = 'pending' and attempts = 0;
      get diagnostics v_dropped = row_count;
      if v_dropped = cardinality(v_messages) then
        v_told_at := null;  -- nobody heard about it, so nothing to wait for
      end if;
      v_messages := '{}';
    end if;

    -- A seat the only person waiting ignored isn't news to them.
    if v_free <= greatest(v_told, v_released) then
      v_told := greatest(v_free, 0);
    elsif v_told_at is null or v_told_at <= now() - interval '10 minutes' then
      select coalesce(array_agg(q.id) filter (where q.id is not null), '{}') into v_new
      from (
        select private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',
          'There''s an open seat in ' || v_title
          || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
          || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, v_tz) as id
        from public.signups su
        join public.characters ch on ch.id = su.character_id
        where su.session_id = s.id and su.status = 'waitlist'
          and private.can_sign_up_now(s, su.player_id)
          and ch.active and not ch.dm_blocked) q;
      if cardinality(v_new) > 0 then
        v_told_at := now();
        v_messages := v_messages || v_new;
      end if;
      v_told := v_free;
    end if;
    -- Else too soon: v_told stays, so the every-minute job tells them later.

    insert into private.waitlist_announcements (session_id, seats, told_at, messages)
    values (s.id, v_told, v_told_at, v_messages)
    on conflict (session_id) do update
      set seats = excluded.seats, told_at = excluded.told_at, messages = excluded.messages;
  end if;
end;
$$;

-- ---- 3. Notes to the DM --------------------------------------------------------------------
-- The whole action is refused, so a note is never lost without the player knowing.
-- Without a note it goes through.
create function private.check_note_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select count(*)
      from public.signups mine
      join public.signups su on su.session_id = mine.session_id and su.player_id = mine.player_id
      join public.signup_notes n on n.signup_id = su.id
      where mine.id = new.signup_id and n.sent_at > now() - interval '1 hour') >= 5 then
    raise exception 'TOO_MANY_NOTES';
  end if;
  return new;
end;
$$;
revoke all on function private.check_note_limit() from public, anon, authenticated;
create trigger check_note_limit
  before insert on public.signup_notes
  for each row execute function private.check_note_limit();

-- ---- 4. Moving a character more than once ----------------------------------------------------
create table private.character_move_notices (
  character_id     uuid primary key references public.characters (id) on delete cascade,
  message_id       uuid references public.discord_messages (id) on delete set null,
  from_campaign_id uuid references public.campaigns (id) on delete set null
);
create index character_move_notices_message_idx  on private.character_move_notices (message_id);
create index character_move_notices_campaign_idx on private.character_move_notices (from_campaign_id);
alter table private.character_move_notices enable row level security;
revoke all on private.character_move_notices from public, anon, authenticated;

-- From 20261229170000. Changed: only the message.
create or replace function public.move_character(p_character_id uuid, p_campaign_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_char    public.characters;
  v_from    text;
  v_to      text;
  v_message uuid;
  v_from_id uuid;
  v_first   uuid;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  -- The lock every signup takes, so one can't slip in halfway.
  perform 1 from public.profiles
  where id = (select owner_id from public.characters where id = p_character_id)
  for no key update;
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;

  if not (v_char.owner_id = v_uid or private.is_admin()
          or (p_campaign_id is not null and v_char.campaign_id is not null
              and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  if v_char.dm_blocked then
    raise exception 'CHARACTER_BLOCKED';
  end if;
  if v_char.campaign_id is not distinct from p_campaign_id then
    raise exception 'SAME_CAMPAIGN';
  end if;
  if private.has_signups(p_character_id) then
    raise exception 'CHARACTER_HAS_SIGNUPS';
  end if;
  if p_campaign_id is not null and not private.campaign_takes_characters(p_campaign_id) then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;

  begin
    update public.characters set campaign_id = p_campaign_id where id = p_character_id;
  exception when unique_violation then
    raise exception 'NAME_TAKEN';
  end;

  if v_char.owner_id = v_uid then
    delete from private.character_move_notices where character_id = p_character_id;
  else
    -- An earlier move the player hasn't been told about yet: one message for
    -- both, from where the character was to where it is now.
    v_from_id := v_char.campaign_id;
    update public.discord_messages m set state = 'expired'
    from private.character_move_notices n
    where n.character_id = p_character_id and m.id = n.message_id
      and m.state = 'pending' and m.attempts = 0
    returning n.from_campaign_id into v_first;
    if found then
      v_from_id := v_first;
      if v_from_id is not distinct from p_campaign_id then
        delete from private.character_move_notices where character_id = p_character_id;
        return;  -- back where it was, and they never heard of it
      end if;
    end if;
    select name into v_from from public.campaigns where id = v_from_id;
    select name into v_to   from public.campaigns where id = p_campaign_id;
    v_message := private.queue_discord_message(v_char.owner_id, 'character_moved',
      'Your character **' || private.discord_plain(v_char.name) || '** was moved'
        || coalesce(' from ' || private.discord_plain(v_from), '')
        || coalesce(' to ' || private.discord_plain(v_to), ' and has no campaign for now') || '.',
      now() + interval '3 days');
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), now() + interval '3 days', private.home_timezone())
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = v_char.owner_id);
    insert into private.character_move_notices (character_id, message_id, from_campaign_id)
    values (p_character_id, v_message, v_from_id)
    on conflict (character_id) do update
      set message_id = excluded.message_id, from_campaign_id = excluded.from_campaign_id;
  end if;
end;
$$;

-- ---- 5. Longest session -----------------------------------------------------------------------
alter table public.sessions
  add constraint sessions_longest check (ends_at - starts_at <= interval '24 hours');

-- ---- 6. Messages for a role someone no longer has ------------------------------------------------
-- From 20261230070000, plus the role.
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
         or (not new.notify_problems and kind = 'app_problem')
         or (new.role <> 'admin' and kind in ('new_user', 'app_problem'))
         or (new.role = 'player' and kind in ('signup_dm', 'dm_reminder', 'dm_roster_change')));
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_reminders, notify_new_users, notify_problems, role
  on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_new_users and not new.notify_new_users)
        or (old.notify_problems and not new.notify_problems)
        or old.role is distinct from new.role)
  execute function private.drop_unwanted_messages();

-- The same for a DM who no longer runs a campaign.
create function private.drop_former_dm_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages m
  set state = 'expired'
  where m.profile_id = old.profile_id and m.state = 'pending'
    and m.id in (
      select n.message_id from private.signup_notices n
      join public.sessions s on s.id = n.session_id
      where n.profile_id = old.profile_id and n.kind = 'signup_dm' and s.campaign_id = old.campaign_id
      union all
      select d.message_id from private.dm_reminders d
      join public.sessions s on s.id = d.session_id
      where d.profile_id = old.profile_id and s.campaign_id = old.campaign_id);
  return null;
end;
$$;
revoke all on function private.drop_former_dm_messages() from public, anon, authenticated;
create trigger drop_former_dm_messages
  after delete on public.campaign_staff
  for each row execute function private.drop_former_dm_messages();

-- ---- 7. Has the bot been removed? ---------------------------------------------------------------
-- From 20261230070000. Changed: only the "bot_out" check.
create or replace function private.find_problems()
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
  -- Test messages don't count.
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
          and m.kind <> 'test'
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

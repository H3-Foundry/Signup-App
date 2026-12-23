-- =============================================================================
-- Waitlist, part 2: timed offers
-- =============================================================================
-- Until now a freed seat went to whoever tapped first. From here on it is held
-- for the first eligible person in line, who gets a Discord message with an
-- exact deadline. Owner decisions, 2026-12-22:
--   * an offer lasts 4 hours before game day and 1 hour on game day;
--   * the clock stops from 10 PM to 9 AM, in the venue's time zone, and
--     messages wait until 9 AM too;
--   * every offer ends at the latest 1 hour before the game starts;
--   * no answer = to the bottom of the line, and offers keep cycling;
--   * after that cutoff, open seats are first come, first served;
--   * someone who turned on "Seat me automatically" on their profile (off by
--     default) is seated without asking when they're next in line, game day
--     included. Someone who holds a seat at another table at the same time is
--     never moved: they get an offer and choose;
--   * if the only person waiting ignores an offer, the seat opens to anyone and
--     they hear no more about it;
--   * players can choose to get waitlist messages at night too. The clock on
--     an offer still stops overnight.
--
-- One internal function, private.advance_waitlist(session), does all of it:
-- ends late offers, makes new ones, and announces open seats after the cutoff.
-- It runs
--   * inside every action that can free or take a seat, in the same transaction;
--   * after a DM changes a session's cap, status or times (trigger);
--   * once a minute, for deadlines that pass while nobody does anything.
--
-- Taking an offered seat is claim_seat() (or switch_seat() for someone who
-- holds a seat at the same time), so every seat is still taken in one place.
-- Declining is leave_waitlist().
--
-- Free seats = cap - confirmed - open offers, counted under the session lock.
--
-- Needs 20261222210000_discord_messages (the message queue).
-- After applying, set the site's address once per project, for the link in
-- the messages (without it they say "open the signup app"):
--   insert into private.settings (key, value) values ('site_url', 'https://...');
-- =============================================================================

-- ---- 1. Settings ------------------------------------------------------------------
-- One row. Admins can change it; no page for it yet.
create table public.waitlist_settings (
  id                boolean primary key default true check (id),
  offer_minutes     int  not null default 240 check (offer_minutes between 10 and 2880),
  game_day_minutes  int  not null default 60  check (game_day_minutes between 10 and 1440),
  quiet_from        time not null default '22:00',
  quiet_until       time not null default '09:00',
  cutoff_minutes    int  not null default 60  check (cutoff_minutes between 0 and 1440),
  -- Less than this left before the cutoff: no new offer, the seat goes
  -- straight to first come, first served (owner decision: 6 minutes).
  min_offer_minutes int  not null default 6  check (min_offer_minutes between 1 and 60),
  updated_at        timestamptz not null default now(),
  check (quiet_until < quiet_from)
);
insert into public.waitlist_settings default values;

create trigger set_updated_at before update on public.waitlist_settings
  for each row execute function private.set_updated_at();

alter table public.waitlist_settings enable row level security;
revoke all on public.waitlist_settings from public, anon, authenticated;
grant select on public.waitlist_settings to anon, authenticated;
grant update (offer_minutes, game_day_minutes, quiet_from, quiet_until, cutoff_minutes, min_offer_minutes)
  on public.waitlist_settings to authenticated;
grant select, insert, update, delete on public.waitlist_settings to service_role;
create policy "waitlist_settings: public read" on public.waitlist_settings
  for select to anon, authenticated using (true);
create policy "waitlist_settings: admin update" on public.waitlist_settings
  for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));

-- Per player, on the profile page.
alter table public.profiles
  add column waitlist_auto_seat boolean not null default false,
  add column waitlist_overnight boolean not null default false;
grant update (waitlist_auto_seat, waitlist_overnight) on public.profiles to authenticated;

-- ---- 2. Offers ----------------------------------------------------------------------
create table public.waitlist_offers (
  id         uuid primary key default gen_random_uuid(),
  signup_id  uuid not null references public.signups (id) on delete cascade,
  session_id uuid not null references public.sessions (id) on delete cascade,
  offered_at timestamptz not null default now(),
  expires_at timestamptz not null,
  -- open; accepted; declined (left the waitlist); expired (no answer in time);
  -- closed (session cancelled or started, or the DM lowered the cap);
  -- seated (has automatic seating on: got the seat without an offer)
  outcome    text not null default 'open'
             check (outcome in ('open', 'accepted', 'declined', 'expired', 'closed', 'seated')),
  closed_at  timestamptz,
  message_id uuid references public.discord_messages (id) on delete set null,
  check ((outcome = 'open') = (closed_at is null))
);
create unique index waitlist_offers_one_open_per_signup
  on public.waitlist_offers (signup_id) where (outcome = 'open');
create index waitlist_offers_open_by_session
  on public.waitlist_offers (session_id) where (outcome = 'open');
create index waitlist_offers_signup on public.waitlist_offers (signup_id, offered_at desc);
create index waitlist_offers_message on public.waitlist_offers (message_id);

-- Players read their own offers, a session's managers all of that session's.
-- Nobody writes to it directly.
alter table public.waitlist_offers enable row level security;
revoke all on public.waitlist_offers from public, anon, authenticated;
grant select on public.waitlist_offers to authenticated;
grant select, insert, update, delete on public.waitlist_offers to service_role;
create policy "waitlist_offers: own or session managers" on public.waitlist_offers
  for select to authenticated
  using (
    exists (select 1 from public.signups su
            where su.id = signup_id and su.player_id = (select auth.uid()))
    or private.can_manage_session(session_id)
  );

-- After the cutoff: how many open seats the waitlist has been told about, so
-- each newly opened seat is announced once.
create table private.waitlist_announcements (
  session_id uuid primary key references public.sessions (id) on delete cascade,
  seats      int not null
);
alter table private.waitlist_announcements enable row level security;
revoke all on private.waitlist_announcements from public, anon, authenticated;

-- Before the cutoff: how many seats are open to anyone because the only person
-- waiting ignored an offer. They aren't offered again until someone takes them.
create table private.waitlist_released (
  session_id uuid primary key references public.sessions (id) on delete cascade,
  seats      int not null
);
alter table private.waitlist_released enable row level security;
revoke all on private.waitlist_released from public, anon, authenticated;

-- ---- 3. Deadline --------------------------------------------------------------------
-- Works in the venue's local time, one day at a time. Examples for a Sunday
-- 5 PM game: Friday 1 PM -> Friday 5 PM; Saturday 8 PM -> Sunday 10 AM (two
-- hours used on Saturday, then at most one hour on game day); Sunday 3:30 PM
-- -> Sunday 4 PM (cutoff).
create function private.offer_deadline(
  p_from      timestamptz,
  p_starts_at timestamptz,
  p_timezone  text
)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  c          public.waitlist_settings;
  v_local    timestamp := p_from at time zone p_timezone;
  v_game_day date := (p_starts_at at time zone p_timezone)::date;
  v_left     interval;
  v_day_end  timestamp;
begin
  select * into strict c from public.waitlist_settings;
  v_left := make_interval(mins => c.offer_minutes);
  loop
    -- Inside the quiet hours the clock waits for the morning.
    if v_local::time >= c.quiet_from then
      v_local := v_local::date + 1 + c.quiet_until;
    elsif v_local::time < c.quiet_until then
      v_local := v_local::date + c.quiet_until;
    end if;
    if v_local::date >= v_game_day then
      v_left := least(v_left, make_interval(mins => c.game_day_minutes));
    end if;
    v_day_end := v_local::date + c.quiet_from;
    exit when v_local + v_left <= v_day_end;
    v_left := v_left - (v_day_end - v_local);
    v_local := v_day_end;
  end loop;
  return least((v_local + v_left) at time zone p_timezone,
               p_starts_at - make_interval(mins => c.cutoff_minutes));
end;
$$;

-- ---- 4. Small helpers ---------------------------------------------------------------
-- End one signup's open offer, and drop its message if it hasn't gone out yet.
create function private.close_waitlist_offer(p_signup_id uuid, p_outcome text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_message uuid;
begin
  update public.waitlist_offers
  set outcome = p_outcome, closed_at = now()
  where signup_id = p_signup_id and outcome = 'open'
  returning message_id into v_message;

  update public.discord_messages set state = 'expired'
  where id = v_message and state = 'pending';
end;
$$;

-- When a waitlist message may go out: now, or at the end of the quiet hours
-- (owner decision: nobody is messaged about a seat at night). If waiting would
-- make it useless, because its deadline comes first, it goes out now.
create function private.waitlist_send_time(
  p_now      timestamptz,
  p_deadline timestamptz,
  p_timezone text
)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  c         public.waitlist_settings;
  v_local   timestamp := p_now at time zone p_timezone;
  v_morning timestamptz;
begin
  select * into strict c from public.waitlist_settings;
  if v_local::time >= c.quiet_from then
    v_morning := (v_local::date + 1 + c.quiet_until) at time zone p_timezone;
  elsif v_local::time < c.quiet_until then
    v_morning := (v_local::date + c.quiet_until) at time zone p_timezone;
  end if;
  if v_morning is null or v_morning >= p_deadline then
    return p_now;
  end if;
  return v_morning;
end;
$$;

create function private.queue_waitlist_message(
  p_profile_id uuid,
  p_kind       text,
  p_body       text,
  p_expires_at timestamptz,
  p_timezone   text,
  -- Useless after this time, if that's before it expires.
  p_send_by    timestamptz default null
)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_id uuid := private.queue_discord_message(p_profile_id, p_kind, p_body, p_expires_at);
begin
  update public.discord_messages
  set next_attempt_at = private.waitlist_send_time(now(), coalesce(p_send_by, p_expires_at), p_timezone)
  where id = v_id
    and not (select waitlist_overnight from public.profiles where id = p_profile_id);
  return v_id;
end;
$$;

-- The last line of every waitlist message.
create function private.session_link(p_session_id uuid, p_action text)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select p_action || ' here: <' || rtrim(value, '/') || '/#s-' || p_session_id || '>'
     from private.settings where key = 'site_url'),
    p_action || ' in the signup app.');
$$;

-- Someone who was seated automatically and hasn't been told yet no longer has
-- the seat: drop the message.
create function private.drop_seated_message(p_signup_id uuid)
returns void
language sql
set search_path = ''
as $$
  update public.discord_messages m set state = 'expired'
  from public.waitlist_offers o
  where o.signup_id = p_signup_id and o.outcome = 'seated'
    and m.id = o.message_id and m.state = 'pending';
$$;

-- The title of a confirmed seat the player holds in another session at the
-- same time, or null.
create function private.clashing_seat(p_player_id uuid, s public.sessions)
returns text
language sql
stable
set search_path = ''
as $$
  select o.title
  from public.signups su join public.sessions o on o.id = su.session_id
  where su.player_id = p_player_id and su.status = 'confirmed'
    and o.status <> 'cancelled' and o.id <> s.id
    and tstzrange(o.starts_at, o.ends_at, '[)') && tstzrange(s.starts_at, s.ends_at, '[)')
  order by o.starts_at limit 1;
$$;

-- Seats the next person in line, if they turned that on and have no other seat
-- at that time. Returns whether it did.
-- The caller holds the session lock and has checked that a seat is free (or
-- held for them) and that the character can sign up.
create function private.seat_automatically(
  p_signup_id uuid,
  s           public.sessions,
  p_timezone  text,
  p_title     text
)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_player  uuid;
  v_message uuid;
begin
  select player_id into strict v_player from public.signups where id = p_signup_id;

  -- Seating someone needs their player lock, like claim_seat(). It's taken
  -- after the session lock here, so never wait for it: if that player is busy
  -- this instant, they get (or keep) an offer instead.
  perform 1 from public.profiles
  where id = v_player and waitlist_auto_seat
  for no key update skip locked;
  if not found or private.clashing_seat(v_player, s) is not null then
    return false;
  end if;

  perform private.close_waitlist_offer(p_signup_id, 'closed');
  update public.signups
  set status = 'confirmed', confirmed_at = now(), waitlist_rank = null
  where id = p_signup_id;
  v_message := private.queue_waitlist_message(v_player, 'waitlist_seated',
    'You have a seat in ' || p_title || E'.\n'
    || 'You were next on the waitlist and chose to be seated automatically. '
    || E'If you can''t make it, please cancel so someone else can play.\n'
    || private.session_link(s.id, 'See or cancel your signup'), s.starts_at, p_timezone,
    -- An early game: tell them at night rather than an hour before it starts.
    s.starts_at - (select make_interval(mins => cutoff_minutes) from public.waitlist_settings));
  insert into public.waitlist_offers
    (signup_id, session_id, expires_at, outcome, closed_at, message_id)
  values (p_signup_id, s.id, now(), 'seated', now(), v_message);
  return true;
end;
$$;

-- ---- 5. advance_waitlist() -------------------------------------------------------------
-- The caller must hold the lock on the session row. p_actor is the player who
-- is claiming a seat here right now: they get an offer, which their claim then
-- accepts, and are never seated automatically under their own claim.
create function private.advance_waitlist(p_session_id uuid, p_actor uuid default null)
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
  v_title := '"' || s.title || '" ('
          || to_char(s.starts_at at time zone v_tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';

  -- The game was moved earlier: offers end earlier too.
  update public.waitlist_offers set expires_at = v_cutoff
  where session_id = s.id and outcome = 'open' and expires_at > v_cutoff;

  -- a. No answer in time: to the bottom of the line.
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

  if s.general_open_at is not null and now() < s.general_open_at then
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
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
        and cs.allows_signups
        and not exists (select 1 from public.waitlist_offers o
                        where o.signup_id = su.id and o.outcome = 'open')
      order by su.waitlist_rank
      limit 1;
      exit when not found;

      select count(*) = 1 into v_sole from public.signups
      where session_id = s.id and status = 'waitlist';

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

      v_clash := private.clashing_seat(r.player_id, s);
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
    -- d. Past the cutoff: tell everyone waiting, once per opened seat.
    select seats into v_told from private.waitlist_announcements where session_id = s.id;
    -- A seat the only person waiting ignored isn't news to them.
    if v_free > greatest(coalesce(v_told, 0), v_released) then
      perform private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',
        'There''s an open seat in ' || v_title
        || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
        || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, v_tz)
      from public.signups su
      join public.characters ch on ch.id = su.character_id
      where su.session_id = s.id and su.status = 'waitlist'
        and ch.active and not ch.dm_blocked;
    end if;
    insert into private.waitlist_announcements (session_id, seats) values (s.id, greatest(v_free, 0))
    on conflict (session_id) do update set seats = excluded.seats;
  end if;
end;
$$;

-- ---- 6. The player lock --------------------------------------------------------------
-- Making an offer writes a message row for ANOTHER player, which makes
-- Postgres take a light lock on that player's profile. "for update" blocks
-- that lock, so two people acting on one session could wait for each other
-- (a deadlock). "for no key update" still makes one player's own taps queue
-- up, without blocking it. This is the only change in this function.
create or replace function private.lock_and_check_signup(
  p_uid          uuid,
  p_session_id   uuid,
  p_character_id uuid
)
returns public.sessions
language plpgsql
set search_path = ''
as $$
declare
  v_session public.sessions;
begin
  if p_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  -- 1. Lock the player, then the session.
  perform 1 from public.profiles where id = p_uid for no key update;
  if not found then
    raise exception 'NOT_LOGGED_IN' using detail = 'no profile row';
  end if;

  select * into v_session from public.sessions where id = p_session_id for update;
  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  -- 2. Session is open for signups.
  if v_session.status <> 'published' then
    raise exception 'SESSION_NOT_OPEN';
  end if;
  if now() >= v_session.starts_at then
    raise exception 'SESSION_STARTED';
  end if;
  -- Only the general open time applies so far. The priority window (a later
  -- phase 2 step) adds: regulars may sign up from priority_open_at.
  if v_session.general_open_at is not null and now() < v_session.general_open_at then
    raise exception 'SIGNUPS_NOT_OPEN_YET'
      using detail = v_session.general_open_at::text;
  end if;

  -- 3. Character belongs to the caller, is active and not blocked.
  perform 1 from public.characters
  where id = p_character_id and owner_id = p_uid and active;
  if not found then
    raise exception 'CHARACTER_INVALID';
  end if;
  perform 1 from public.characters where id = p_character_id and dm_blocked;
  if found then
    raise exception 'CHARACTER_BLOCKED';
  end if;

  -- 3b. The character plays in this session's campaign, and the campaign's
  --     status allows signups.
  perform 1 from public.characters
  where id = p_character_id and campaign_id = v_session.campaign_id;
  if not found then
    raise exception 'CHARACTER_WRONG_CAMPAIGN';
  end if;
  perform 1
  from public.campaigns c
  join public.campaign_statuses cs on cs.id = c.status_id
  where c.id = v_session.campaign_id and cs.allows_signups;
  if not found then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;

  return v_session;
end;
$$;

-- ---- 7. claim_seat() --------------------------------------------------------------------
-- Changed: seats held for others don't count as free; an open offer is marked
-- accepted. New error codes:
--   SEAT_HELD      a seat is open but held for someone on the waitlist
--   OFFER_EXPIRED  the caller's own offer ran out and the seat moved on
create or replace function public.claim_seat(
  p_session_id   uuid,
  p_character_id uuid,
  p_note_to_dm   text default null
)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_session   public.sessions;
  v_confirmed int;
  v_held      int;
  v_last      text;
  v_signup    public.signups;
begin
  -- 1-3. Locks, session open, character allowed.
  v_session := private.lock_and_check_signup(v_uid, p_session_id, p_character_id);

  -- Bring the line up to date first: end late offers, hold free seats for
  -- whoever is next. (Undone if this call ends in an error; the timer then
  -- does it within a minute.)
  perform private.advance_waitlist(p_session_id, v_uid);

  -- 4. Not already seated here (a waitlist entry is fine: step 7 converts it).
  select * into v_signup from public.signups
  where session_id = p_session_id and player_id = v_uid and status <> 'cancelled';
  if v_signup.status = 'confirmed' then
    raise exception 'ALREADY_SIGNED_UP';
  end if;

  -- 5. No confirmed seat in an overlapping, non-cancelled session.
  perform 1
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.player_id = v_uid
    and su.status = 'confirmed'
    and s.status <> 'cancelled'
    and s.id <> p_session_id
    and tstzrange(s.starts_at, s.ends_at, '[)')
        && tstzrange(v_session.starts_at, v_session.ends_at, '[)');
  if found then
    raise exception 'OVERLAPPING_SEAT';
  end if;

  -- 6. Seat available, not counting seats held for other people.
  select count(*) into v_confirmed
  from public.signups
  where session_id = p_session_id and status = 'confirmed';
  select count(*) into v_held
  from public.waitlist_offers
  where session_id = p_session_id and outcome = 'open'
    and signup_id is distinct from v_signup.id;
  if v_confirmed + v_held >= v_session.seat_cap then
    select outcome into v_last from public.waitlist_offers
    where signup_id = v_signup.id order by offered_at desc limit 1;
    if v_last = 'expired' then
      raise exception 'OFFER_EXPIRED';
    elsif v_confirmed < v_session.seat_cap then
      raise exception 'SEAT_HELD';
    end if;
    raise exception 'SESSION_FULL';
  end if;

  -- 7. Claim: turn the waitlist entry into the seat, or add a new row.
  if v_signup.id is not null then
    update public.signups
    set status = 'confirmed',
        character_id = p_character_id,
        note_to_dm = coalesce(nullif(btrim(p_note_to_dm), ''), note_to_dm),
        confirmed_at = now(),
        waitlist_rank = null
    where id = v_signup.id
    returning * into v_signup;
    perform private.close_waitlist_offer(v_signup.id, 'accepted');
  else
    insert into public.signups (session_id, player_id, character_id, status, note_to_dm, confirmed_at)
    values (p_session_id, v_uid, p_character_id, 'confirmed',
            nullif(btrim(p_note_to_dm), ''), now())
    returning * into v_signup;
  end if;

  -- After the cutoff, this keeps the count of announced seats right.
  perform private.advance_waitlist(p_session_id);
  return v_signup;
end;
$$;

-- ---- 8. join_waitlist() -------------------------------------------------------------------
-- Changed: "full" now includes seats held for others.
create or replace function public.join_waitlist(
  p_session_id   uuid,
  p_character_id uuid,
  p_note_to_dm   text default null
)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_session   public.sessions;
  v_taken     int;
  v_signup    public.signups;
begin
  v_session := private.lock_and_check_signup(v_uid, p_session_id, p_character_id);
  perform private.advance_waitlist(p_session_id);

  select * into v_signup from public.signups
  where session_id = p_session_id and player_id = v_uid and status <> 'cancelled';
  if v_signup.status = 'confirmed' then
    raise exception 'ALREADY_SIGNED_UP';
  elsif v_signup.status = 'waitlist' then
    raise exception 'ALREADY_ON_WAITLIST';
  end if;

  select (select count(*) from public.signups
          where session_id = p_session_id and status = 'confirmed')
       + (select count(*) from public.waitlist_offers
          where session_id = p_session_id and outcome = 'open')
  into v_taken;
  if v_taken < v_session.seat_cap then
    raise exception 'SEATS_AVAILABLE';
  end if;

  -- Bottom of the line. The session lock stops two people getting one rank.
  insert into public.signups (session_id, player_id, character_id, status, note_to_dm, waitlist_rank)
  values (p_session_id, v_uid, p_character_id, 'waitlist', nullif(btrim(p_note_to_dm), ''),
          (select coalesce(max(waitlist_rank), 0) + 1 from public.signups
           where session_id = p_session_id and status = 'waitlist'))
  returning * into v_signup;

  return v_signup;
end;
$$;

-- ---- 9. leave_waitlist() --------------------------------------------------------------------
-- Changed: also how a player declines an offer. The seat goes to the next
-- person in the same transaction.
create or replace function public.leave_waitlist(p_signup_id uuid)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := auth.uid();
  v_signup public.signups;
  v_starts timestamptz;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  select * into v_signup from public.signups
  where id = p_signup_id and player_id = v_uid;
  if not found then
    raise exception 'NOT_ON_WAITLIST';
  end if;

  select starts_at into v_starts from public.sessions
  where id = v_signup.session_id for update;
  if now() >= v_starts then
    raise exception 'SESSION_STARTED';
  end if;

  -- Checked again here, under the session lock.
  update public.signups
  set status = 'cancelled', cancelled_at = now(), waitlist_rank = null
  where id = p_signup_id and status = 'waitlist'
  returning * into v_signup;
  if not found then
    raise exception 'NOT_ON_WAITLIST';
  end if;

  perform private.close_waitlist_offer(v_signup.id, 'declined');
  perform private.advance_waitlist(v_signup.session_id);
  return v_signup;
end;
$$;

-- ---- 10. cancel_signup() ----------------------------------------------------------------------
-- Changed: the freed seat is offered to the waitlist in the same transaction.
-- It now handles confirmed seats only; a waitlist entry goes through
-- leave_waitlist(), so an offer can't be left behind.
create or replace function public.cancel_signup(p_signup_id uuid)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_signup  public.signups;
  v_starts  timestamptz;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  select * into v_signup from public.signups
  where id = p_signup_id and player_id = v_uid;
  if not found then
    raise exception 'SIGNUP_NOT_FOUND';
  end if;
  if v_signup.status = 'waitlist' then
    return public.leave_waitlist(p_signup_id);
  end if;

  -- Lock the session (serialises with claim_seat) and read its start time.
  select starts_at into v_starts from public.sessions
  where id = v_signup.session_id for update;

  if now() >= v_starts then
    raise exception 'SESSION_STARTED';
  end if;

  update public.signups
  set status = 'cancelled', cancelled_at = now()
  where id = p_signup_id and status = 'confirmed'
  returning * into v_signup;

  if not found then
    raise exception 'ALREADY_CANCELLED';
  end if;
  perform private.drop_seated_message(v_signup.id);

  perform private.advance_waitlist(v_signup.session_id);
  return v_signup;
end;
$$;

-- ---- 11. switch_seat() ---------------------------------------------------------------------------
-- Changed: the old seat goes to that session's waitlist (step 5), and the
-- player lock (see section 6).
create or replace function public.switch_seat(
  p_from_signup_id uuid,
  p_session_id     uuid,
  p_character_id   uuid,
  p_note_to_dm     text default null
)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := auth.uid();
  v_from   public.signups;
  v_old    public.sessions;
  v_new    public.sessions;
  v_result public.signups;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  -- 1. Lock the player (serialises this player's claims), then both sessions.
  perform 1 from public.profiles where id = v_uid for no key update;
  if not found then
    raise exception 'NOT_LOGGED_IN' using detail = 'no profile row';
  end if;

  select * into v_from from public.signups
  where id = p_from_signup_id and player_id = v_uid and status = 'confirmed';
  if not found then
    raise exception 'SWITCH_FROM_INVALID';
  end if;
  if v_from.session_id = p_session_id then
    raise exception 'SWITCH_SAME_SESSION';
  end if;

  perform 1 from public.sessions
  where id in (v_from.session_id, p_session_id)
  order by id
  for update;

  select * into v_old from public.sessions where id = v_from.session_id;
  select * into v_new from public.sessions where id = p_session_id;
  if v_new.id is null then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  -- 2. The old seat must be a live seat the player could cancel, and it must
  --    clash with the new session (otherwise a plain signup is the right call).
  if v_old.status = 'cancelled' then
    raise exception 'SWITCH_FROM_INVALID';
  end if;
  if now() >= v_old.starts_at then
    raise exception 'SESSION_STARTED';
  end if;
  if not (tstzrange(v_old.starts_at, v_old.ends_at, '[)')
          && tstzrange(v_new.starts_at, v_new.ends_at, '[)')) then
    raise exception 'NOT_OVERLAPPING';
  end if;

  -- 3. Give up the old seat.
  update public.signups
  set status = 'cancelled', cancelled_at = now()
  where id = v_from.id;
  perform private.drop_seated_message(v_from.id);

  -- 4. Take the new one. Any refusal raises and rolls back step 3.
  v_result := public.claim_seat(p_session_id, p_character_id, p_note_to_dm);

  -- 5. Offer the old seat to that session's waitlist.
  perform private.advance_waitlist(v_from.session_id);
  return v_result;
end;
$$;

-- ---- 12. When a DM changes the session --------------------------------------------------------------
-- More seats, a cancelled session, a new time: act on it right away.
create function private.session_changed_waitlist()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.advance_waitlist(new.id);
  return null;
end;
$$;
create trigger advance_waitlist
  after update of seat_cap, status, starts_at, general_open_at, venue_id on public.sessions
  for each row
  when ((old.seat_cap, old.status, old.starts_at, old.general_open_at, old.venue_id)
        is distinct from
        (new.seat_cap, new.status, new.starts_at, new.general_open_at, new.venue_id))
  execute function private.session_changed_waitlist();

-- ---- 13. Every minute ---------------------------------------------------------------------------------
-- A session someone is acting on right now is skipped; that action does the
-- same work. A problem in one session doesn't stop the others.
create function private.advance_all_waitlists()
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
      end if;
    exception when others then
      raise warning 'advance_waitlist failed for session %: %', v_id, sqlerrm;
    end;
  end loop;
  -- Send what was just queued now, not at the next minute.
  perform private.kick_discord_sender();
end;
$$;

revoke execute on function
  private.offer_deadline(timestamptz, timestamptz, text),
  private.close_waitlist_offer(uuid, text),
  private.session_link(uuid, text),
  private.waitlist_send_time(timestamptz, timestamptz, text),
  private.queue_waitlist_message(uuid, text, text, timestamptz, text, timestamptz),
  private.drop_seated_message(uuid),
  private.clashing_seat(uuid, public.sessions),
  private.seat_automatically(uuid, public.sessions, text, text),
  private.advance_waitlist(uuid, uuid),
  private.session_changed_waitlist(),
  private.advance_all_waitlists()
  from public, anon, authenticated;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('advance-waitlists', '* * * * *', 'select private.advance_all_waitlists()');
  else
    raise notice 'pg_cron not installed: waitlist timer not scheduled';
  end if;
end
$do$;

-- ---- 14. Public board -----------------------------------------------------------------------------------
-- seats_left no longer counts held seats; seats_held is new (last column).
create or replace view public.session_board as
select
  s.id,
  s.campaign_id,
  c.name            as campaign_name,
  ct.key            as campaign_type,
  ct.label          as campaign_type_label,
  s.title,
  s.starts_at,
  s.ends_at,
  v.name            as venue_name,
  v.timezone        as venue_timezone,
  t.name            as table_name,
  dm.display_name   as dm_name,
  s.min_level,
  s.max_level,
  s.description,
  s.status,
  s.seat_cap,
  coalesce(cnt.confirmed, 0)                         as seats_taken,
  greatest(s.seat_cap - coalesce(cnt.confirmed, 0) - held.offers, 0) as seats_left,
  s.priority_open_at,
  s.general_open_at,
  s.recap,
  held.offers                                        as seats_held
from public.sessions s
join public.campaigns   c on c.id = s.campaign_id
join public.campaign_types ct on ct.id = c.type_id
join public.venues      v on v.id = s.venue_id
join public.game_tables t on t.id = s.table_id
left join public.profiles dm on dm.id = s.dm_id
left join lateral (
  select count(*)::int as confirmed
  from public.signups su
  where su.session_id = s.id and su.status = 'confirmed'
) cnt on true
cross join lateral (
  select count(*)::int as offers
  from public.waitlist_offers o
  where o.session_id = s.id and o.outcome = 'open'
) held
where s.status <> 'draft';

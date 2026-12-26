-- =============================================================================
-- Early signup for regulars (phase 2, priority windows, step 4)
-- =============================================================================
-- Until now everyone could sign up from a session's general_open_at. From here
-- on, a campaign's regulars can sign up from priority_open_at. Owner decisions,
-- 2026-12-25 and 26:
--   * regulars may sign up early, but no seat is held for them;
--   * nobody else can sign up OR join the waitlist before the general opening,
--     even with the link;
--   * if nobody qualifies as a regular (which includes a campaign with too
--     little attendance history), everyone can sign up from the priority time;
--   * a waitlist seat that its only taker ignored goes to regulars first while
--     the window is open. That follows from the rule above: until the general
--     opening, only regulars can claim it.
--
-- The check is in the database, in the one function every signup, switch and
-- waitlist entry goes through: private.lock_and_check_signup().
--
-- Opening times nobody set (owner decision, 2026-12-26): the session's own
-- times, else the campaign's, else 3 days before for regulars and the day of
-- the session for everyone, both at 10:01 AM venue time. So an empty time no
-- longer means "open as soon as it is published". They follow the session when
-- a DM moves it to another date; times a DM set stay. Sessions that exist today
-- keep the times they have, and the published ones without any stay open.
-- Seats already taken are never touched when a time or someone's attendance
-- changes.
--
-- Needs 20261222230000_waitlist_offers and 20261226170000_attendance_history.
-- =============================================================================

-- ---- 1. When signup opens for one player -----------------------------------------
-- null = open as soon as the session is published.
create function private.signup_opens_at(s public.sessions, p_player_id uuid)
returns timestamptz
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if s.priority_open_at is null or s.general_open_at is null then
    return s.general_open_at;
  end if;
  if exists (select 1 from private.regular_status(s.id, p_player_id) r
             where r.is_regular or r.nobody_qualifies) then
    return s.priority_open_at;
  end if;
  return s.general_open_at;
end;
$$;

-- Asks who is a regular only while it matters: inside the window.
create function private.can_sign_up_now(s public.sessions, p_player_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if s.general_open_at is null or now() >= s.general_open_at then
    return true;
  end if;
  if s.priority_open_at is null or now() < s.priority_open_at then
    return false;
  end if;
  return now() >= private.signup_opens_at(s, p_player_id);
end;
$$;

revoke execute on function
  private.signup_opens_at(public.sessions, uuid),
  private.can_sign_up_now(public.sessions, uuid)
  from public, anon, authenticated;

-- ---- 2. For the session cards -------------------------------------------------------
-- The signed-in player's own opening time for sessions that have a priority
-- window and aren't open to everyone yet. early says why it is the priority
-- time: 'regular', or 'everyone' when nobody qualifies; null = it isn't.
-- Tells a player only about themselves.
create function public.my_signup_openings(p_session_ids uuid[])
returns table (session_id uuid, opens_at timestamptz, early text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id,
         case when r.is_regular or r.nobody_qualifies then s.priority_open_at else s.general_open_at end,
         case when r.is_regular then 'regular' when r.nobody_qualifies then 'everyone' end
  from public.sessions s
  cross join lateral private.regular_status(s.id, auth.uid()) r
  where s.id = any (p_session_ids)
    and auth.uid() is not null
    and s.status = 'published'
    and s.priority_open_at is not null
    and now() < s.general_open_at;
$$;
revoke execute on function public.my_signup_openings(uuid[]) from public, anon;
grant  execute on function public.my_signup_openings(uuid[]) to authenticated, service_role;

-- ---- 3. The check every signup goes through --------------------------------------------
-- Changed: only the opening time.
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
  -- Regulars from priority_open_at, everyone else from general_open_at.
  if not private.can_sign_up_now(v_session, p_uid) then
    raise exception 'SIGNUPS_NOT_OPEN_YET'
      using detail = private.signup_opens_at(v_session, p_uid)::text;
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

-- ---- 4. The waitlist during the window ------------------------------------------------------
-- Changed: it starts at the priority time instead of the general opening, and
-- until the general opening it offers, seats and announces only to players who
-- may sign up now. Anyone else in line (the DM moved the times after they
-- joined) keeps their place.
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
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked;
    end if;
    insert into private.waitlist_announcements (session_id, seats) values (s.id, greatest(v_free, 0))
    on conflict (session_id) do update set seats = excluded.seats;
  end if;
end;
$$;

-- A DM moving the priority time, or changing the session's rule, acts right away too.
drop trigger advance_waitlist on public.sessions;
create trigger advance_waitlist
  after update of seat_cap, status, starts_at, priority_open_at, general_open_at, venue_id,
                  regular_n, regular_m on public.sessions
  for each row
  when ((old.seat_cap, old.status, old.starts_at, old.priority_open_at, old.general_open_at,
         old.venue_id, old.regular_n, old.regular_m)
        is distinct from
        (new.seat_cap, new.status, new.starts_at, new.priority_open_at, new.general_open_at,
         new.venue_id, new.regular_n, new.regular_m))
  execute function private.session_changed_waitlist();

-- ---- 5. Opening times nobody set --------------------------------------------------------------
-- Which of a session's two times a DM set. The others are the usual ones, and
-- move along when the session moves to another date (owner decision,
-- 2026-12-26). Kept by the trigger below, whatever a client sends.
alter table public.sessions
  add column priority_open_custom boolean not null default false,
  add column general_open_custom  boolean not null default false;
-- Times that exist today: nobody recorded who set them, so they stay put.
update public.sessions
set priority_open_custom = priority_open_at is not null,
    general_open_custom  = general_open_at is not null;

-- Changed: 3 days before / same day at 10:01 when the campaign has no times
-- either; and it now also runs on updates, when a DM empties a time, saves a
-- draft without them, or moves the session.
-- Error code added: PRIORITY_AFTER_GENERAL.
create or replace function private.session_defaults()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  c  public.campaigns;
  tz text;
  local_date date;
  v_moved boolean;
  v_fill_priority boolean;
  v_fill_general  boolean;
begin
  select * into c from public.campaigns where id = new.campaign_id;
  select timezone into tz from public.venues where id = new.venue_id;
  local_date := (new.starts_at at time zone tz)::date;

  if tg_op = 'INSERT' then
    if new.title is null or btrim(new.title) = '' then
      new.title := c.name;
    end if;
    v_fill_priority := new.priority_open_at is null;
    v_fill_general  := new.general_open_at is null;
    new.priority_open_custom := not v_fill_priority;
    new.general_open_custom  := not v_fill_general;
  else
    v_moved := new.venue_id <> old.venue_id
               or local_date <> (old.starts_at at time zone tz)::date;

    if new.general_open_at is null then
      -- Published with an empty time from before this rule: leave it open.
      v_fill_general := old.general_open_at is not null or old.status = 'draft';
      new.general_open_custom := false;
    elsif new.general_open_at is distinct from old.general_open_at then
      v_fill_general := false;
      new.general_open_custom := true;
    else
      v_fill_general := v_moved and not old.general_open_custom;
      new.general_open_custom := old.general_open_custom;
    end if;

    if new.priority_open_at is null then
      v_fill_priority := old.priority_open_at is not null or old.status = 'draft';
      new.priority_open_custom := false;
    elsif new.priority_open_at is distinct from old.priority_open_at then
      v_fill_priority := false;
      new.priority_open_custom := true;
    else
      -- Also when everyone's time changes: the usual one may have been held
      -- back to it (see below).
      v_fill_priority := not old.priority_open_custom
        and (v_moved or new.general_open_at is distinct from old.general_open_at);
      new.priority_open_custom := old.priority_open_custom;
    end if;
  end if;

  if v_fill_general then
    new.general_open_at :=
      ((local_date - coalesce(c.general_open_days_before, 0))
       + coalesce(c.general_open_time, time '10:01')) at time zone tz;
  end if;
  if v_fill_priority then
    new.priority_open_at :=
      ((local_date - coalesce(c.priority_open_days_before, 3))
       + coalesce(c.priority_open_time, time '10:01')) at time zone tz;
  end if;

  -- Everyone's time is earlier than the usual one for regulars: no window.
  if not new.priority_open_custom and new.priority_open_at > new.general_open_at then
    new.priority_open_at := new.general_open_at;
  end if;

  -- A usual time can land at or after the start (10:01 for a morning game), and
  -- so can a DM's own time once the session moves. Say so clearly instead of
  -- failing a check constraint.
  if new.general_open_at >= new.starts_at then
    raise exception 'OPEN_TIME_AFTER_START'
      using detail = format('signups would open at %s, after the session starts at %s',
                            new.general_open_at, new.starts_at),
            hint = 'Set general_open_at (and priority_open_at) explicitly for this session.';
  end if;
  if new.priority_open_at > new.general_open_at then
    raise exception 'PRIORITY_AFTER_GENERAL'
      using detail = format('regulars at %s, everyone at %s', new.priority_open_at, new.general_open_at);
  end if;

  return new;
end;
$$;

create trigger session_defaults_on_update
  before update of starts_at, venue_id, status, priority_open_at, general_open_at,
                   priority_open_custom, general_open_custom on public.sessions
  for each row execute function private.session_defaults();

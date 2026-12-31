-- =============================================================================
-- A Discord message that confirms a signup (owner decisions, 2026-12-31)
--
--   Signed up, or took an offered or open seat:  "You have a seat in ..."
--   Switched games:                              the same, naming the old seat
--   Joined a waitlist:                           "You're number 2 on the waitlist
--                                                for ...", with the button
--                                                "Leave the waitlist"
--
-- For every signup, on the site or with a button in Discord. Someone seated
-- automatically already gets a message for that, so no second one. Sent at any
-- hour, because the player is there right now. Cancelling takes the link to the
-- site: no button for it.
--
-- Its own switch on the profile page, notify_signups, on by default.
--
-- The message goes out within a minute. If the player cancels, leaves or gets a
-- seat before that, it's dropped.
--
-- Adds a column and a table; changes no existing data. Needs 20261231235800.
-- =============================================================================

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles add column notify_signups boolean not null default true;
grant update (notify_signups) on public.profiles to authenticated;

-- From 20261230080000. Changed: one line, marked "New".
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
         or (not new.notify_signups and kind in ('signup_confirmed', 'signup_waiting'))  -- New.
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
  after update of notify_openings, notify_seats, notify_signups, notify_reminders, notify_new_users,
    notify_problems, role
  on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_signups and not new.notify_signups)
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_new_users and not new.notify_new_users)
        or (old.notify_problems and not new.notify_problems)
        or old.role is distinct from new.role)
  execute function private.drop_unwanted_messages();

-- ---- 2. The message --------------------------------------------------------------------
-- The latest confirmation for a signup.
create table private.signup_confirmations (
  signup_id  uuid primary key references public.signups (id) on delete cascade,
  message_id uuid not null references public.discord_messages (id) on delete cascade
);
create index signup_confirmations_message on private.signup_confirmations (message_id);
alter table private.signup_confirmations enable row level security;
revoke all on private.signup_confirmations from public, anon, authenticated;

-- p_gave_up: the game whose seat they gave up for this one, if any.
create function private.signup_confirmation_body(su public.signups, p_gave_up text)
returns text
language sql
stable
set search_path = ''
as $$
  select case when su.status = 'confirmed' then 'You have a seat in '
           else 'You''re number ' || (select count(*) from public.signups w
                  where w.session_id = s.id and w.status = 'waitlist'
                    and w.waitlist_rank <= su.waitlist_rank) || ' on the waitlist for ' end
    || private.session_title(s, v.timezone) || ' as ' || private.discord_plain(ch.name) || E'.\n'
    || case when p_gave_up is null then ''
         else 'You gave up your seat in "' || private.discord_plain(p_gave_up) || E'".\n' end
    || private.session_link(s.id, case when su.status = 'confirmed'
         then 'See or cancel your signup' else 'See the session' end)
    || E'\nYou can turn these messages off on your profile.'
  from public.sessions s
  join public.venues v on v.id = s.venue_id
  join public.characters ch on ch.id = su.character_id
  where s.id = su.session_id;
$$;

-- Not sent yet, and no longer the latest news.
create function private.drop_signup_confirmation(p_signup_id uuid)
returns void
language sql
set search_path = ''
as $$
  update public.discord_messages m set state = 'expired'
  from private.signup_confirmations c
  where c.signup_id = p_signup_id and m.id = c.message_id and m.state = 'pending';
$$;

-- Queues the confirmation, in place of one that is still waiting.
create function private.confirm_signup(p_signup_id uuid, p_gave_up text default null)
returns void
language plpgsql
set search_path = ''
as $$
declare
  su        public.signups;
  v_message uuid;
begin
  select g.* into su from public.signups g
  join public.profiles p on p.id = g.player_id and p.notify_signups
  where g.id = p_signup_id and g.status <> 'cancelled';
  if not found then
    return;
  end if;

  perform private.drop_signup_confirmation(su.id);
  v_message := private.queue_discord_message(su.player_id,
    case when su.status = 'confirmed' then 'signup_confirmed' else 'signup_waiting' end,
    private.signup_confirmation_body(su, p_gave_up),
    (select starts_at from public.sessions where id = su.session_id));
  if v_message is null then
    return;
  end if;
  if su.status = 'waitlist' then
    perform private.with_buttons(v_message, su.id, 'leave');
  end if;
  insert into private.signup_confirmations (signup_id, message_id) values (su.id, v_message)
  on conflict (signup_id) do update set message_id = excluded.message_id;
end;
$$;

-- However a seat or a place in line changes, an older confirmation isn't sent.
create function private.signup_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.drop_signup_confirmation(new.id);
  return null;
end;
$$;
create trigger drop_signup_confirmation
  after update of status on public.signups
  for each row when (old.status is distinct from new.status)
  execute function private.signup_changed();

-- ---- 3. When it's sent --------------------------------------------------------------------
-- These three are from 20261222230000. Changed: one new line in each, marked "New".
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
  perform private.confirm_signup(v_signup.id);  -- New.
  return v_signup;
end;
$$;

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

  perform private.confirm_signup(v_signup.id);  -- New.
  return v_signup;
end;
$$;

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
  -- New: replaces the message from step 4, to name the old seat too.
  perform private.confirm_signup(v_result.id, v_old.title);
  return v_result;
end;
$$;

-- ---- Nobody calls the parts from outside --------------------------------------------------------
revoke execute on function
  private.signup_confirmation_body(public.signups, text),
  private.drop_signup_confirmation(uuid),
  private.confirm_signup(uuid, text),
  private.signup_changed()
from public, anon, authenticated;

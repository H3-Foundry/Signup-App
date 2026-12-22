-- =============================================================================
-- Waitlist, part 1: joining and leaving
-- =============================================================================
-- A player can wait for a seat in a full session. A waitlist entry is a row in
-- public.signups with status 'waitlist' (the value has been in the enum since
-- phase 1), so one person can't be both seated and waiting in one session.
--
-- New:
--   signups.waitlist_rank       order in the line; lowest is first
--   join_waitlist()             join the line of a full session
--   leave_waitlist()            leave it
--   session_roster.waitlist_position   1, 2, 3... (public, like the names)
-- Changed:
--   claim_seat()                a waiting player can now take an open seat;
--                               their waitlist row becomes the confirmed one
--
-- NOT in this step: timed offers. Until they are built, a freed seat goes to
-- whoever claims it first, waiting or not.
--
-- Additive: the app version before this change keeps working with it, so
-- apply this migration BEFORE deploying the app code that uses it.
-- =============================================================================

-- ---- The line -------------------------------------------------------------------
-- A rank, not a position: joining takes max+1, and moving someone to the top
-- (needed later) takes min-1, without renumbering the others.
alter table public.signups
  add column waitlist_rank int,
  add constraint signups_waitlist_has_rank
    check (status <> 'waitlist' or waitlist_rank is not null);

create unique index signups_waitlist_order
  on public.signups (session_id, waitlist_rank) where (status = 'waitlist');

-- ---- Shared signup rules ----------------------------------------------------------
-- The checks that apply both to taking a seat and to waiting for one, moved
-- out of claim_seat() unchanged so the two can't drift apart. Locks the
-- player, then the session (the lock order used everywhere), and returns the
-- locked session. Internal: only the functions below call it.
create function private.lock_and_check_signup(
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
  perform 1 from public.profiles where id = p_uid for update;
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

revoke execute on function private.lock_and_check_signup(uuid, uuid, uuid)
  from public, anon, authenticated;

-- ---- claim_seat() -----------------------------------------------------------------
-- Same rules, same error codes. The one change is step 4/7: a player who is
-- on this session's waitlist used to get ALREADY_SIGNED_UP; now their row
-- turns into the confirmed seat. An empty note keeps the note they joined with.
-- CREATE OR REPLACE keeps the grants (authenticated and service_role only).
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
  v_signup    public.signups;
begin
  -- 1-3. Locks, session open, character allowed.
  v_session := private.lock_and_check_signup(v_uid, p_session_id, p_character_id);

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

  -- 6. Seat available.
  select count(*) into v_confirmed
  from public.signups
  where session_id = p_session_id and status = 'confirmed';
  if v_confirmed >= v_session.seat_cap then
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
  else
    insert into public.signups (session_id, player_id, character_id, status, note_to_dm, confirmed_at)
    values (p_session_id, v_uid, p_character_id, 'confirmed',
            nullif(btrim(p_note_to_dm), ''), now())
    returning * into v_signup;
  end if;

  return v_signup;
end;
$$;

-- ---- join_waitlist() --------------------------------------------------------------
-- Same rules as claim_seat(), except that the session must be full, and that
-- holding a seat in an overlapping session is allowed (HANDOFF: waitlist
-- entries don't count as overlapping seats).
-- Error codes: claim_seat()'s, minus SESSION_FULL and OVERLAPPING_SEAT, plus
--   SEATS_AVAILABLE (a seat is open: sign up instead),
--   ALREADY_ON_WAITLIST.
create function public.join_waitlist(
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
  v_signup    public.signups;
begin
  v_session := private.lock_and_check_signup(v_uid, p_session_id, p_character_id);

  select * into v_signup from public.signups
  where session_id = p_session_id and player_id = v_uid and status <> 'cancelled';
  if v_signup.status = 'confirmed' then
    raise exception 'ALREADY_SIGNED_UP';
  elsif v_signup.status = 'waitlist' then
    raise exception 'ALREADY_ON_WAITLIST';
  end if;

  select count(*) into v_confirmed
  from public.signups
  where session_id = p_session_id and status = 'confirmed';
  if v_confirmed < v_session.seat_cap then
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

revoke execute on function public.join_waitlist(uuid, uuid, text) from public, anon;
grant  execute on function public.join_waitlist(uuid, uuid, text) to authenticated, service_role;

-- ---- leave_waitlist() -------------------------------------------------------------
-- Separate from cancel_signup() on purpose: it can only remove a waitlist
-- entry. If the player got a seat in the meantime, tapping "Leave" on an old
-- page must not give that seat up.
-- Error codes: NOT_LOGGED_IN, NOT_ON_WAITLIST, SESSION_STARTED.
create function public.leave_waitlist(p_signup_id uuid)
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

  return v_signup;
end;
$$;

revoke execute on function public.leave_waitlist(uuid) from public, anon;
grant  execute on function public.leave_waitlist(uuid) to authenticated, service_role;

-- ---- Public roster: position in the line --------------------------------------------
-- Same view with one column added at the end (null for confirmed seats).
-- CREATE OR REPLACE keeps its grants.
create or replace view public.session_roster as
select
  su.session_id,
  su.id             as signup_id,
  su.status,
  p.display_name    as player_name,
  ch.name           as character_name,
  ch.species,
  (select sum(x.class_level)::int from public.character_classes x
    where x.character_id = ch.id)                         as total_level,
  (select string_agg(x.class_name || ' ' || x.class_level
                     || coalesce(' (' || x.subclass || ')', ''), ' / ' order by x.position)
     from public.character_classes x where x.character_id = ch.id) as classes,
  su.created_at,
  case when su.status = 'waitlist' then
    (row_number() over (partition by su.session_id, su.status order by su.waitlist_rank))::int
  end               as waitlist_position
from public.signups su
join public.sessions   s  on s.id = su.session_id
join public.profiles   p  on p.id = su.player_id
join public.characters ch on ch.id = su.character_id
where s.status <> 'draft'
  and su.status in ('confirmed', 'waitlist');

-- =============================================================================
-- switch_seat(): move a confirmed seat to an overlapping session in one step
-- =============================================================================
-- Owner decision 2026-12-22. A player who holds a confirmed seat and taps
-- "Switch to this session" on an overlapping session gives up the old seat
-- and takes the new one in a single transaction. If anything about the new
-- seat fails (full, closed, started, wrong character...), the whole call
-- rolls back and the player keeps the old seat. Doing "cancel, then sign up"
-- from the app could leave them with no seat at all (rule 7: seat claims are
-- atomic).
--
-- A switch cancels the old seat, so it follows cancel_signup()'s rule: it is
-- refused once the old session has started. claim_seat() refuses a new seat
-- once the new session has started.
--
-- How it works:
--   1. Lock the player, then both sessions in id order (two players
--      switching in opposite directions can't deadlock).
--   2. Check the old signup: the caller's, confirmed, session not cancelled,
--      not started, and overlapping the new session.
--   3. Cancel the old signup.
--   4. Call claim_seat() for the new session. It re-checks every signup rule
--      (open, started, character, campaign, overlap, seats). An error there
--      undoes step 3 because it is the same transaction.
--
-- Error codes (the app maps them to friendly text in src/lib/messages.ts):
--   NOT_LOGGED_IN, SWITCH_FROM_INVALID, SWITCH_SAME_SESSION, NOT_OVERLAPPING,
--   SESSION_STARTED (old session started), plus every claim_seat() code.
--
-- Phase 2 waitlist note: the freed seat is not offered to anyone yet. When
-- the waitlist is built, offering it belongs right after step 3.
-- =============================================================================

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
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  -- 1. Lock the player (serialises this player's claims), then both sessions.
  perform 1 from public.profiles where id = v_uid for update;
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

  -- 4. Take the new one. Any refusal raises and rolls back step 3.
  return public.claim_seat(p_session_id, p_character_id, p_note_to_dm);
end;
$$;

revoke execute on function public.switch_seat(uuid, uuid, uuid, text) from public, anon;
grant  execute on function public.switch_seat(uuid, uuid, uuid, text) to authenticated, service_role;

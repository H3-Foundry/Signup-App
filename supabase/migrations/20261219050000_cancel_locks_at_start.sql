-- =============================================================================
-- cancel_signup(): refuse once the session has started
-- =============================================================================
-- Until now a player could cancel at any time, even after the game ended,
-- which would rewrite a past roster. claim_seat() already refuses with
-- SESSION_STARTED once a session starts; cancel_signup() now does the same.
--
-- Error codes (the app maps them to friendly text):
--   NOT_LOGGED_IN, SIGNUP_NOT_FOUND, SESSION_STARTED, ALREADY_CANCELLED
--
-- A signup in a session the DM cancelled can still be cancelled before its
-- start time (harmless, and it tidies the player's own list).
--
-- CREATE OR REPLACE keeps the function's owner and grants (execute for
-- authenticated and service_role, none for anon), so no grants are repeated.
-- =============================================================================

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

  -- Lock the session (serialises with claim_seat, so phase 2 can offer the
  -- freed seat in the same transaction) and read its start time.
  select starts_at into v_starts from public.sessions
  where id = v_signup.session_id for update;

  if now() >= v_starts then
    raise exception 'SESSION_STARTED';
  end if;

  update public.signups
  set status = 'cancelled', cancelled_at = now()
  where id = p_signup_id and status <> 'cancelled'
  returning * into v_signup;

  if not found then
    raise exception 'ALREADY_CANCELLED';
  end if;

  return v_signup;
end;
$$;

-- =============================================================================
-- Switching tables: a note to the DM of the session the player is leaving
-- =============================================================================
-- Owner decision, 2026-12-28: when a player switches, they can write to both
-- DMs, the one they are leaving and the one they are joining. Both optional.
--
-- switch_seat() already takes the note for the new session and is unchanged.
-- This function calls it, then stores the other note with the seat given up,
-- so it shows under Messages for that session's DMs, marked Cancelled. It is one
-- transaction: if the switch is refused, no note is saved.
--
-- Needs 20261227220000_signup_note_messages.
-- =============================================================================
create function public.switch_seat_with_notes(
  p_from_signup_id  uuid,
  p_session_id      uuid,
  p_character_id    uuid,
  p_note_to_dm      text default null,
  p_note_to_old_dm  text default null
)
returns public.signups
language plpgsql security definer
set search_path = ''
as $$
declare
  v_result public.signups;
begin
  -- Refuses unless the old seat is the caller's own.
  v_result := public.switch_seat(p_from_signup_id, p_session_id, p_character_id, p_note_to_dm);

  if btrim(p_note_to_old_dm) <> '' then
    insert into public.signup_notes (signup_id, body)
    values (p_from_signup_id, btrim(p_note_to_old_dm));
  end if;
  return v_result;
end;
$$;

revoke execute on function public.switch_seat_with_notes(uuid, uuid, uuid, text, text) from public, anon;
grant  execute on function public.switch_seat_with_notes(uuid, uuid, uuid, text, text) to authenticated, service_role;

-- =============================================================================
-- Cancelling: a note to the DM
-- =============================================================================
-- Owner request, 2026-12-28: a player who cancels without switching can also
-- leave the DM a note. Optional.
--
-- cancel_signup() is unchanged. This function calls it, then stores the note
-- with the signup given up, so it shows under Messages for that session's DMs,
-- marked Cancelled. It is one transaction: if the cancel is refused, no note is
-- saved, and if the note can't be saved, the seat is kept.
--
-- Needs 20261227220000_signup_note_messages.
-- =============================================================================
create function public.cancel_signup_with_note(
  p_signup_id   uuid,
  p_note_to_dm  text default null
)
returns public.signups
language plpgsql security definer
set search_path = ''
as $$
declare
  v_result public.signups;
begin
  -- Refuses unless the signup is the caller's own.
  v_result := public.cancel_signup(p_signup_id);

  if btrim(p_note_to_dm) <> '' then
    insert into public.signup_notes (signup_id, body)
    values (p_signup_id, btrim(p_note_to_dm));
  end if;
  return v_result;
end;
$$;

revoke execute on function public.cancel_signup_with_note(uuid, text) from public, anon;
grant  execute on function public.cancel_signup_with_note(uuid, text) to authenticated, service_role;

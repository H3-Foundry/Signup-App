-- A session can't go back to draft while a player has a seat or is on its
-- waitlist (owner decision, 2026-12-29). A draft is hidden from players, so
-- they would keep a place they can't see, and a seat there blocks signing up
-- for another table at the same time. The DM cancels it instead, and can make
-- a new session with the same details.
--
-- Also from cancelled: cancelling leaves the signups on the session.
-- Without anyone on it, going back to draft still works.
--
-- The UPDATE holds the session row lock, so this can't miss a signup made at
-- the same moment (claiming a seat and joining the waitlist lock the same row).
-- Security definer: counts every signup, whatever the caller may read.
-- Error code: SESSION_HAS_PLAYERS.
create function private.check_back_to_draft()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.signups
             where session_id = new.id and status <> 'cancelled') then
    raise exception 'SESSION_HAS_PLAYERS';
  end if;
  return new;
end;
$$;
revoke execute on function private.check_back_to_draft() from public, anon, authenticated;

create trigger check_back_to_draft
  before update of status on public.sessions
  for each row
  when (new.status = 'draft' and old.status <> 'draft')
  execute function private.check_back_to_draft();

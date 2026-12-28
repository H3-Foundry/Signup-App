-- A DM can move players out by lowering the seat cap until 1 hour before the
-- session starts (owner decision, 2026-12-28). From then on the cap can still
-- go up, or down as far as the seats taken.
--
-- Replaces the check from 20261227060000_lower_seat_cap; only the CAP_TOO_LATE
-- part is new. create or replace keeps the function's permissions.
-- Error codes: NOT_ALLOWED, SESSION_NOT_FOUND, SESSION_NOT_OPEN,
--   SESSION_STARTED, CAP_TOO_LATE
create or replace function private.check_can_move_players(p_session_id uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
declare
  s public.sessions;
begin
  if not private.can_manage_session(p_session_id) then
    raise exception 'NOT_ALLOWED';
  end if;
  select * into s from public.sessions where id = p_session_id;
  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;
  if s.status <> 'published' then
    raise exception 'SESSION_NOT_OPEN';
  end if;
  if now() >= s.starts_at then
    raise exception 'SESSION_STARTED';
  end if;
  if now() >= s.starts_at - interval '1 hour' then
    raise exception 'CAP_TOO_LATE';
  end if;
end;
$$;

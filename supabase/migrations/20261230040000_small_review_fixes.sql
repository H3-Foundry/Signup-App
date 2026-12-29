-- =============================================================================
-- Small fixes and one speed-up
--   1. Length limits the app already has, now also in the database.
--   2. cancel_signup(): cancelling while the DM lowers the cap.
--   3. sessions_with_my_notes(): faster, same answer.
-- =============================================================================

-- ---- 1. Length limits ---------------------------------------------------------
-- The same numbers as in the app. The older checks on names measure the text
-- without spaces around it, so these also count those.
alter table public.characters
  add constraint characters_species_length check (length(species) <= 64),
  add constraint characters_name_length    check (length(name) <= 64);
alter table public.character_classes
  add constraint character_classes_name_length check (length(class_name) <= 40);
alter table public.profiles
  add constraint profiles_display_name_length check (length(display_name) <= 64);
alter table public.venues
  add constraint venues_name_length    check (length(name) <= 80),
  add constraint venues_address_length check (length(address) <= 200);
alter table public.game_tables
  add constraint game_tables_name_length check (length(name) <= 40);
alter table public.sessions
  add constraint sessions_title_padding check (length(title) <= 120);
alter table public.campaigns
  add constraint campaigns_name_padding check (length(name) <= 80);

-- ---- 2. Cancelling just as the DM lowers the cap ---------------------------------
-- From 20261222230000. Changed: the waitlist check now comes after the lock. A
-- player moved to the waitlist in that instant leaves it, instead of being told
-- they had already cancelled while still waiting.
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

  -- Lock the session (serialises with claim_seat) and read its start time.
  select starts_at into v_starts from public.sessions
  where id = v_signup.session_id for update;

  if now() >= v_starts then
    raise exception 'SESSION_STARTED';
  end if;

  -- Read again under the lock: the DM may have moved them to the waitlist just now.
  if exists (select 1 from public.signups where id = p_signup_id and status = 'waitlist') then
    return public.leave_waitlist(p_signup_id);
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

-- ---- 3. The number on the Messages tab --------------------------------------------
-- It's read on every page. Who may read a session's notes is still decided by
-- the same functions, but once per campaign instead of once per session. Only
-- sessions that name the caller as DM are checked one by one.
create or replace function private.sessions_with_my_notes()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.id
  from public.sessions s
  where s.id in (select su.session_id
                 from public.signup_notes n join public.signups su on su.id = n.signup_id)
    and ((select private.is_admin())
         or s.campaign_id in (select c.id from public.campaigns c where private.is_campaign_staff(c.id))
         or case when s.dm_id = (select auth.uid()) then private.can_read_session(s.id) else false end);
$$;

-- =============================================================================
-- Messages to players don't mention regulars (owner decision, 2027-01-01)
--
-- Who can sign up when doesn't change, only the texts:
--   Early message:   "You can sign up now for <session>, a session of <campaign>."
--   The same, full:  "The table is already full. You can join the waitlist now
--                     for <session>, a session of <campaign>."
--   Reminder:        "Signup is now open, and 3 seats are left."
--   A tap too soon:  "Signup for this session hasn't opened yet."
--   Channel post:    "Signup is open: <session>, a session of <campaign>"
-- A session named after its campaign gives the name once. Messages to DMs still
-- say "regulars".
--
-- Functions only: no data changes by itself. The timer then rewrites messages
-- that are still waiting, and edits the channel posts of upcoming games.
-- Needs 20261231235900.
-- =============================================================================

-- New: ", a session of <campaign>", or nothing if the session has that name.
create function private.session_of(s public.sessions)
returns text
language sql
stable
set search_path = ''
as $$
  select case when lower(btrim(c.name)) = lower(btrim(s.title)) then ''
              else ', a session of ' || private.discord_plain(c.name) end
  from public.campaigns c where c.id = s.campaign_id;
$$;
revoke execute on function private.session_of(public.sessions) from public, anon, authenticated;

-- From 20261231235000. Changed: the reminder's second line and everything from
-- "when v_free > 0 then" on.
create or replace function private.signup_message_body(s public.sessions, p_tz text, p_kind text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_free  int     := private.free_seats(s);
  v_title text    := private.session_title(s, p_tz);
begin
  return case
    when p_kind = 'signup_reminder' and v_free > 0 then
      'Reminder: you haven''t signed up for ' || v_title || E'.\n'
      || 'Signup is now open, and '
      || case when v_free = 1 then '1 seat is' else v_free || ' seats are' end || E' left.\n'
    when p_kind = 'signup_reminder' then
      'Reminder: you haven''t signed up for ' || v_title || E'.\n'
      || E'The table is full, but you can join the waitlist in case a seat opens.\n'
    when v_free > 0 then
      'You can sign up now for ' || v_title || private.session_of(s) || E'.\n'
      || E'No seat is held for you, so sign up to get one.\n'
    else
      'The table is already full. You can join the waitlist now for ' || v_title
      || private.session_of(s) || E'.\n'
    end
    || private.session_link(s.id, case when v_free > 0 then 'Sign up' else 'Join the waitlist' end)
    || E'\nYou can turn these messages off on your profile.';
end;
$$;

-- From 20261226240000. Changed: the first line of a post about an open signup.
create or replace function private.channel_post_body(s public.sessions, p_game_date date)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_tz       text;
  v_campaign text;
  v_local    timestamp;
  v_title    text := private.discord_plain(s.title);
  v_when     text;
  v_where    text;   -- "Campaign, " unless the title already says it
  v_free     int;
begin
  select v.timezone into strict v_tz from public.venues v where v.id = s.venue_id;
  select c.name into strict v_campaign from public.campaigns c where c.id = s.campaign_id;
  v_local := s.starts_at at time zone v_tz;
  v_when  := to_char(v_local, 'FMDy, Mon FMDD, FMHH12:MI AM');
  v_where := case when v_campaign = s.title then '' else private.discord_plain(v_campaign) || ', ' end;

  if s.status = 'cancelled' then
    return '**Cancelled: "' || v_title || E'"**\n'
      || v_where || to_char(p_game_date, 'FMDy, Mon FMDD');
  end if;
  if v_local::date <> p_game_date then
    return '**Moved: "' || v_title || E'"**\n'
      || v_where || 'now ' || v_when || ' (was ' || to_char(p_game_date, 'FMDy, Mon FMDD') || E')\n'
      || private.session_link(s.id, 'Details');
  end if;
  if not private.open_to_everyone(s) then
    return '**Signup is closed: "' || v_title || E'"**\n' || v_where || v_when;
  end if;

  v_free := s.seat_cap
    - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
    - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open');
  return '**Signup is open: "' || v_title || '"' || private.session_of(s) || E'**\n' || v_when || E'\n'
    || case when v_free > 0
         then v_free || ' of ' || s.seat_cap || case when s.seat_cap = 1 then ' seat' else ' seats' end
              || E' left\n' || private.session_link(s.id, 'Sign up')
         else E'The table is full, but you can join the waitlist\n'
              || private.session_link(s.id, 'Join the waitlist')
       end;
end;
$$;

-- From 20261231235500. Changed: the text for SIGNUPS_NOT_OPEN_YET.
create or replace function private.tap_refusal(p_code text, s public.sessions)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when p_code = 'SESSION_STARTED' and now() < s.starts_at then
      'Your other game has already started, so you can''t switch. You kept your seat.'
    when p_code = 'SESSION_STARTED' then 'This session has already started.'
    when p_code in ('SESSION_NOT_OPEN', 'SESSION_NOT_FOUND') then 'This session isn''t open for signups.'
    when p_code = 'SIGNUPS_NOT_OPEN_YET' then 'Signup for this session hasn''t opened yet.'
    when p_code = 'SIGNUP_UNAVAILABLE' then 'Unable to sign up, please contact an admin.'
    when p_code = 'CHARACTER_INVALID' then 'Your character for this game isn''t active any more.'
    when p_code = 'CHARACTER_BLOCKED' then
      'A DM blocked your character, so it can''t sign up. Contact the DM.'
    when p_code = 'CHARACTER_WRONG_CAMPAIGN' then 'Your character plays in a different campaign now.'
    when p_code = 'CAMPAIGN_NOT_OPEN' then 'This campaign isn''t taking signups right now.'
    else 'Something went wrong, and nothing was changed. Try again, or use the site.'
  end;
$$;

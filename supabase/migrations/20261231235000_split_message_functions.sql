-- =============================================================================
-- The two long message functions, split into short ones (owner request,
-- 2026-12-31). Players see no change: same rules, same messages, same timing.
--
--   advance_waitlist()       who gets a free seat; now calls
--     close_lapsed_offers()          a. no answer in time, or can't be reached
--     withdraw_extra_offers()        b. the DM lowered the number of seats
--     seat_people_with_offers()      automatic seating for someone with an offer
--     offer_free_seats()             c. hold each free seat for the next in line
--     seat_people_in_line()          automatic seating when it's too late for c
--     announce_open_seats()          d. tell everyone still waiting
--
--   send_signup_messages()   signup has opened; now calls
--     drop_outdated_signup_messages()  not true any more: never send them
--     tell_dms_signup_opened()         the message to whoever runs the game
--     tell_regulars_signup_opened()    the messages to the campaign's regulars
--
-- The wording of a longer message has its own function, ending in _body().
-- To change one step, replace only its function.
--
-- All of these are internal: only the two at the top are called from outside.
-- Changes no data. Needs 20261231233000.
-- =============================================================================

-- ---- Used by both ------------------------------------------------------------------

-- "Title" (Sat, Jan 3, 5:00 PM)
create function private.session_title(s public.sessions, p_tz text)
returns text
language sql
stable
set search_path = ''
as $$
  select '"' || private.discord_plain(s.title) || '" ('
      || to_char(s.starts_at at time zone p_tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';
$$;

-- Seats that are neither taken nor held for someone. Below zero if the DM
-- lowered the number of seats under what was promised.
create function private.free_seats(s public.sessions)
returns int
language sql
stable
set search_path = ''
as $$
  select (s.seat_cap
    - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
    - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open'))::int;
$$;

-- ---- advance_waitlist() ---------------------------------------------------------------

-- Could this person take a seat right now? If not they are skipped, not removed.
create function private.waitlist_ready(su public.signups, s public.sessions)
returns boolean
language sql
stable
set search_path = ''
as $$
  select private.can_sign_up_now(s, su.player_id)
     and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
     and cs.allows_signups
  from public.characters ch, public.campaigns ca
  join public.campaign_statuses cs on cs.id = ca.status_id
  where ch.id = su.character_id and ca.id = s.campaign_id;
$$;

create function private.close_lapsed_offers(s public.sessions, p_cutoff timestamptz, p_actor uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
begin
  -- The game was moved earlier: offers end earlier too.
  update public.waitlist_offers set expires_at = p_cutoff
  where session_id = s.id and outcome = 'open' and expires_at > p_cutoff;

  -- The offer's message can't be delivered: skip them for this seat. They
  -- keep their place in line. Not the caller: they're here right now.
  perform private.close_waitlist_offer(o.signup_id, 'unreachable')
  from public.waitlist_offers o
  join public.signups su on su.id = o.signup_id
  join public.discord_messages m on m.id = o.message_id
  where o.session_id = s.id and o.outcome = 'open' and m.state = 'failed'
    and su.player_id is distinct from p_actor;

  -- No answer in time: to the bottom of the line.
  for r in
    select o.signup_id from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'open' and o.expires_at <= now()
    order by o.expires_at, o.offered_at
  loop
    perform private.close_waitlist_offer(r.signup_id, 'expired');
    update public.signups
    set waitlist_rank = (select max(waitlist_rank) + 1 from public.signups
                         where session_id = s.id and status = 'waitlist')
    where id = r.signup_id;
  end loop;
end;
$$;

-- The DM lowered the cap below what is promised: withdraw the newest offers.
-- Those players keep their place in line.
create function private.withdraw_extra_offers(s public.sessions, p_tz text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
begin
  for r in
    select o.signup_id, su.player_id
    from public.waitlist_offers o join public.signups su on su.id = o.signup_id
    where o.session_id = s.id and o.outcome = 'open'
    order by o.offered_at desc, su.waitlist_rank desc
    limit greatest(-private.free_seats(s), 0)
  loop
    perform private.close_waitlist_offer(r.signup_id, 'closed');
    perform private.with_buttons(private.queue_waitlist_message(r.player_id, 'waitlist_withdrawn',
      'The seat held for you in ' || private.session_title(s, p_tz)
      || ' is no longer available: the DM reduced the '
      || 'number of seats. You keep your place on the waitlist.', s.starts_at, p_tz), r.signup_id, 'leave');
  end loop;
end;
$$;

-- Someone with an open offer who has since turned automatic seating on, or no
-- longer has a seat at the same time, is seated.
create function private.seat_people_with_offers(s public.sessions, p_tz text, p_actor uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r record;
begin
  for r in
    select su.id
    from public.waitlist_offers o
    join public.signups su on su.id = o.signup_id
    where o.session_id = s.id and o.outcome = 'open'
      and su.player_id is distinct from p_actor
      and private.waitlist_ready(su, s)
  loop
    perform private.seat_automatically(r.id, s, p_tz, private.session_title(s, p_tz));
  end loop;
end;
$$;

-- p_clash: the game they already have a seat in at that time, if any.
-- p_sole: nobody else is waiting who could take the seat.
create function private.waitlist_offer_body(
  s public.sessions, p_tz text, p_deadline timestamptz, p_clash text, p_sole boolean)
returns text
language sql
stable
set search_path = ''
as $$
  select 'A seat has opened in ' || private.session_title(s, p_tz) || E'.\n'
    || 'It''s held for you until **'
    || to_char(p_deadline at time zone p_tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
    || '** (<t:' || extract(epoch from p_deadline)::bigint || E':R>).\n'
    || case when p_clash is null then '' else
         'You already have a seat in "' || p_clash || '" at that time, so you need to choose. '
         || E'Taking this seat gives up that one.\n' end
    || case when p_sole and p_clash is not null then
         'If you don''t answer by then, you stay in "' || p_clash
         || E'" and this seat opens to anyone.\n'
       when p_sole then
         E'If you don''t answer by then, the seat opens to anyone.\n'
       else
         'If you don''t answer by then, it''s offered to the next person and you move to the '
         || E'bottom of the waitlist.\n' end
    || private.session_link(s.id, 'Take it or leave the waitlist');
$$;

-- Holds each free seat for the next person in line who can take it.
-- p_released: free seats that are open to anyone, so nobody gets an offer.
create function private.offer_free_seats(s public.sessions, p_tz text, p_released int, p_actor uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_free     int := private.free_seats(s) - p_released;
  v_sole     boolean;
  v_deadline timestamptz;
  v_message  uuid;
  r          record;
begin
  while v_free > 0 loop
    select su.id, su.player_id into r
    from public.signups su
    where su.session_id = s.id and su.status = 'waitlist'
      and private.waitlist_ready(su, s)
      and not exists (select 1 from public.waitlist_offers o
                      where o.signup_id = su.id and o.outcome = 'open')
      and not private.skipped_for_now(su.id)
    order by su.waitlist_rank
    limit 1;
    exit when not found;

    -- Nobody else to offer it to: whoever was skipped doesn't count.
    -- Nor does anyone who can't sign up right now.
    select count(*) = 1 into v_sole from public.signups w
    where w.session_id = s.id and w.status = 'waitlist'
      and private.waitlist_ready(w, s) and not private.skipped_for_now(w.id);

    -- The only person waiting, and they already let an offer for this seat
    -- run out (nobody has been seated since): open it to anyone.
    if v_sole and exists (
      select 1 from (select o.outcome, o.closed_at from public.waitlist_offers o
                     where o.signup_id = r.id
                     order by o.offered_at desc, o.closed_at desc limit 1) last
      where last.outcome = 'expired'
        and not exists (select 1 from public.signups su
                        where su.session_id = s.id and su.confirmed_at > last.closed_at)
    ) then
      insert into private.waitlist_released (session_id, seats)
      values (s.id, p_released + v_free)
      on conflict (session_id) do update set seats = excluded.seats;
      exit;
    end if;

    if r.player_id is distinct from p_actor
       and private.seat_automatically(r.id, s, p_tz, private.session_title(s, p_tz)) then
      v_free := v_free - 1;
      continue;
    end if;

    v_deadline := private.offer_deadline(now(), s.starts_at, p_tz);
    v_message := private.queue_waitlist_message(r.player_id, 'waitlist_offer',
      private.waitlist_offer_body(s, p_tz, v_deadline,
        private.discord_plain(private.clashing_seat(r.player_id, s)), v_sole),
      v_deadline, p_tz);
    perform private.with_buttons(v_message, r.id, 'offer');
    insert into public.waitlist_offers (signup_id, session_id, expires_at, message_id)
    values (r.id, s.id, v_deadline, v_message);
    v_free := v_free - 1;
  end loop;
end;
$$;

-- Too late for an offer, but automatic seating needs no answer, so it goes on
-- until the cutoff. First in line first, among those who chose it.
create function private.seat_people_in_line(s public.sessions, p_tz text, p_released int, p_actor uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_free int := private.free_seats(s);
  r      record;
begin
  for r in
    select su.id
    from public.signups su
    join public.profiles p on p.id = su.player_id and p.waitlist_auto_seat
    where su.session_id = s.id and su.status = 'waitlist'
      and su.player_id is distinct from p_actor
      and private.waitlist_ready(su, s)
      and not exists (select 1 from public.waitlist_offers o
                      where o.signup_id = su.id and o.outcome = 'open')
      and not private.skipped_for_now(su.id)
    order by su.waitlist_rank
  loop
    exit when v_free <= p_released;  -- a released seat is open to anyone
    if private.seat_automatically(r.id, s, p_tz, private.session_title(s, p_tz)) then
      v_free := v_free - 1;
    end if;
  end loop;
end;
$$;

-- No time for an offer any more: tell everyone waiting, once per opened seat,
-- and at most once every 10 minutes per session.
create function private.announce_open_seats(s public.sessions, p_tz text, p_released int)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_free     int := private.free_seats(s);
  v_told     int;          -- how many open seats people already know about
  v_told_at  timestamptz;
  v_messages uuid[];
  v_new      uuid[];
  v_dropped  int;
begin
  select seats, told_at, messages into v_told, v_told_at, v_messages
  from private.waitlist_announcements where session_id = s.id;
  v_told := coalesce(v_told, 0);
  v_messages := coalesce(v_messages, '{}');

  -- Taken again: whoever wasn't told yet doesn't need to hear about it.
  if v_free <= 0 and cardinality(v_messages) > 0 then
    update public.discord_messages set state = 'expired'
    where id = any (v_messages) and state = 'pending' and attempts = 0;
    get diagnostics v_dropped = row_count;
    if v_dropped = cardinality(v_messages) then
      v_told_at := null;  -- nobody heard about it, so nothing to wait for
    end if;
    v_messages := '{}';
  end if;

  -- A seat the only person waiting ignored isn't news to them.
  if v_free <= greatest(v_told, p_released) then
    v_told := greatest(v_free, 0);
  -- Nobody can take a seat while the campaign is paused. v_told stays, so
  -- they hear of it if the campaign resumes in time.
  elsif not exists (select 1 from public.campaigns ca
                    join public.campaign_statuses cs on cs.id = ca.status_id
                    where ca.id = s.campaign_id and cs.allows_signups) then
    null;
  elsif v_told_at is null or v_told_at <= now() - interval '10 minutes' then
    select coalesce(array_agg(q.id) filter (where q.id is not null), '{}') into v_new
    from (
      select private.with_buttons(private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',
        'There''s an open seat in ' || private.session_title(s, p_tz)
        || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
        || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, p_tz),
        su.id, 'open_seat') as id
      from public.signups su
      join public.characters ch on ch.id = su.character_id
      where su.session_id = s.id and su.status = 'waitlist'
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked) q;
    if cardinality(v_new) > 0 then
      v_told_at := now();
      v_messages := v_messages || v_new;
    end if;
    v_told := v_free;
  end if;
  -- Else too soon: v_told stays, so the every-minute job tells them later.

  insert into private.waitlist_announcements (session_id, seats, told_at, messages)
  values (s.id, v_told, v_told_at, v_messages)
  on conflict (session_id) do update
    set seats = excluded.seats, told_at = excluded.told_at, messages = excluded.messages;
end;
$$;

-- Runs every minute, and after anything that takes or frees a seat. p_actor is
-- the player who did that: they're on the site, so they aren't seated
-- automatically or skipped as unreachable.
create or replace function private.advance_waitlist(p_session_id uuid, p_actor uuid default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  c          public.waitlist_settings;
  s          public.sessions;
  v_tz       text;
  v_cutoff   timestamptz;
  v_released int;
begin
  select * into strict c from public.waitlist_settings;
  select * into s from public.sessions where id = p_session_id;
  if not found then
    return;
  end if;

  -- Cancelled, back to draft, or started: nothing left to offer.
  if s.status <> 'published' or now() >= s.starts_at then
    perform private.close_waitlist_offer(o.signup_id, 'closed')
    from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'open';
    perform private.drop_seated_message(o.signup_id)
    from public.waitlist_offers o
    where o.session_id = s.id and o.outcome = 'seated';
    return;
  end if;

  select timezone into strict v_tz from public.venues where id = s.venue_id;
  v_cutoff := s.starts_at - make_interval(mins => c.cutoff_minutes);

  perform private.close_lapsed_offers(s, v_cutoff, p_actor);
  perform private.withdraw_extra_offers(s, v_tz);

  -- A released seat that was taken, or that the DM removed, is used up.
  update private.waitlist_released
  set seats = least(seats, greatest(private.free_seats(s), 0))
  where session_id = s.id
  returning seats into v_released;
  v_released := coalesce(v_released, 0);

  -- Nobody can sign up yet. (least() ignores a null priority time.)
  if s.general_open_at is not null and now() < least(s.priority_open_at, s.general_open_at) then
    return;
  end if;

  if now() < v_cutoff then
    perform private.seat_people_with_offers(s, v_tz, p_actor);
  end if;

  if now() + make_interval(mins => c.min_offer_minutes) <= v_cutoff then
    delete from private.waitlist_announcements where session_id = s.id;
    perform private.offer_free_seats(s, v_tz, v_released, p_actor);
  else
    if now() < v_cutoff then
      perform private.seat_people_in_line(s, v_tz, v_released, p_actor);
    end if;
    perform private.announce_open_seats(s, v_tz, v_released);
  end if;
end;
$$;

-- ---- send_signup_messages() --------------------------------------------------------------

-- Waiting for the morning, but no longer true: they signed up or joined the
-- waitlist, or the session was cancelled or moved to another date.
create function private.drop_outdated_signup_messages()
returns void
language sql
set search_path = ''
as $$
  update public.discord_messages m set state = 'expired'
  from private.signup_notices n
  join public.sessions s on s.id = n.session_id
  join public.venues   v on v.id = s.venue_id
  where m.id = n.message_id and m.state = 'pending' and m.attempts = 0
    and (s.status <> 'published'
         or (s.starts_at at time zone v.timezone)::date <> n.game_date
         or exists (select 1 from public.signups su
                    where su.session_id = s.id and su.player_id = n.profile_id
                      and su.status in ('confirmed', 'waitlist')));
$$;

-- p_days: days to go until the game when they read it. p_early: only regulars
-- can sign up so far. p_nobody: nobody counts as a regular yet.
create function private.signup_dm_body(
  s public.sessions, p_tz text, p_days int, p_early boolean, p_nobody boolean)
returns text
language sql
stable
set search_path = ''
as $$
  select 'Signup is now open for your session ' || private.session_title(s, p_tz) || E'.\n'
    || case
         when p_early and not p_nobody then
           'Regulars can sign up now, and everyone else from '
           || to_char(s.general_open_at at time zone p_tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM') || E'.\n'
         when p_early then E'Nobody counts as a regular yet, so everyone can sign up now.\n'
         else E'Everyone can sign up now.\n'
       end
    || 'Reminder: you''re running it '
    || case p_days when 0 then 'today' when 1 then 'tomorrow' else 'in ' || p_days || ' days' end
    || E'.\n'
    || private.session_link(s.id, 'See who has signed up')
    || E'\nYou can turn these messages off on your profile.';
$$;

-- Tells whoever runs a session, once its signup is open to anyone.
create function private.tell_dms_signup_opened()
returns void
language plpgsql
set search_path = ''
as $$
declare
  x      record;
  g      public.sessions;
  v_send timestamptz;
  v_id   uuid;
begin
  for x in
    select s.id, v.timezone as tz,
           (s.starts_at at time zone v.timezone)::date as game_date,
           pr.id as dm, pr.waitlist_overnight as overnight,
           s.priority_open_at < s.general_open_at and now() < s.general_open_at as early,
           (select r.nobody_qualifies from private.regular_status(s.id, pr.id) r) as nobody
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    join public.campaigns c on c.id = s.campaign_id
    join public.campaign_statuses cs on cs.id = c.status_id
    join public.profiles pr on pr.notify_openings
      and (pr.id = s.dm_id
           or (s.dm_id is null and exists (
                 select 1 from public.campaign_staff st
                 where st.campaign_id = s.campaign_id and st.profile_id = pr.id)))
    where s.status = 'published' and s.starts_at > now() and cs.allows_signups
      and s.general_open_at is not null
      and least(s.priority_open_at, s.general_open_at) <= now()
      and not exists (select 1 from private.signup_notice_rounds r
                      where r.session_id = s.id and r.done
                        and r.game_date = (s.starts_at at time zone v.timezone)::date)
      and not exists (select 1 from private.signup_notices n
                      where n.session_id = s.id and n.profile_id = pr.id and n.kind = 'signup_dm'
                        and n.game_date = (s.starts_at at time zone v.timezone)::date)
  loop
    select * into strict g from public.sessions where id = x.id;
    v_send := case when x.overnight then now()
                   else private.waitlist_send_time(now(), g.starts_at, x.tz) end;
    v_id := private.queue_discord_message(x.dm, 'signup_dm',
      private.signup_dm_body(g, x.tz, x.game_date - (v_send at time zone x.tz)::date, x.early, x.nobody),
      g.starts_at);
    update public.discord_messages set next_attempt_at = v_send
    where id = v_id and not x.overnight;
    insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
    values (g.id, x.dm, x.game_date, 'signup_dm', v_id);
  end loop;
end;
$$;

-- p_kind: 'signup_opening', or 'signup_reminder' once it's open to everyone.
create function private.signup_message_body(s public.sessions, p_tz text, p_kind text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_open  boolean := now() >= s.general_open_at;  -- open to everyone
  v_free  int     := private.free_seats(s);
  v_title text    := private.session_title(s, p_tz);
begin
  return case
    when p_kind = 'signup_reminder' and v_free > 0 then
      'Reminder: you haven''t signed up for ' || v_title || E'.\n'
      || 'Signup is now open to everyone, and '
      || case when v_free = 1 then '1 seat is' else v_free || ' seats are' end || E' left.\n'
    when p_kind = 'signup_reminder' then
      'Reminder: you haven''t signed up for ' || v_title || E'.\n'
      || E'The table is full, but you can join the waitlist in case a seat opens.\n'
    else
      'Signup is open for ' || v_title || E'.\n'
      || case
           when v_open then ''
           when v_free > 0 then E'You''re a regular, so you can sign up now, before everyone else!\n'
           else E'The table is already full, but you''re a regular, so you can join the waitlist now, before everyone else!\n'
         end
      || case when v_open then ''
         else 'Signup opens for everyone else '
              || to_char(s.general_open_at at time zone p_tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
              || E'.\n' end
      || case when v_free > 0 then E'No seat is held for you, so sign up to get one.\n'
         when v_open then E'The table is already full, but you can join the waitlist.\n'
         else '' end
    end
    || private.session_link(s.id, case when v_free > 0 then 'Sign up' else 'Join the waitlist' end)
    || E'\nYou can turn these messages off on your profile.';
end;
$$;

-- The regulars who should get this message and haven't had it yet.
create function private.regulars_to_tell(s public.sessions, p_game_date date, p_kind text)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select pr.id
  from public.profiles pr
  where pr.notify_openings
    and not exists (select 1 from private.signup_notices n
                    where n.session_id = s.id and n.game_date = p_game_date
                      and n.profile_id = pr.id and n.kind = p_kind)
    and not exists (select 1 from public.signups su
                    where su.session_id = s.id and su.player_id = pr.id
                      and su.status in ('confirmed', 'waitlist'))
    -- not whoever runs it
    and pr.id is distinct from s.dm_id
    and not (s.dm_id is null and exists (
          select 1 from public.campaign_staff st
          where st.campaign_id = s.campaign_id and st.profile_id = pr.id))
    and (p_kind = 'signup_opening' or private.clashing_seat(pr.id, s) is null)
    -- no reminder for someone who gave up a seat or a place in line here
    and (p_kind = 'signup_opening' or not exists (
          select 1 from public.signups su
          where su.session_id = s.id and su.player_id = pr.id and su.status = 'cancelled'))
    and not private.is_banned(pr.id, s.campaign_id)
    and (select r.is_regular from private.regular_status(s.id, pr.id) r);
$$;

-- Tells the regulars when their early signup starts, and reminds them once when
-- it's open to everyone.
create function private.tell_regulars_signup_opened()
returns void
language plpgsql
set search_path = ''
as $$
declare
  x        record;
  g        public.sessions;
  v_open   boolean;   -- open to everyone
  v_kind   text;
  v_body   text;
  v_player uuid;
  v_id     uuid;
begin
  for x in
    select s.id, v.timezone as tz, (s.starts_at at time zone v.timezone)::date as game_date
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    join public.campaigns c on c.id = s.campaign_id
    join public.campaign_statuses cs on cs.id = c.status_id
    where s.status = 'published' and s.starts_at > now() and cs.allows_signups
      and s.priority_open_at < s.general_open_at   -- false if either is null
      and s.priority_open_at <= now()
      and not exists (select 1 from private.signup_notice_rounds r
                      where r.session_id = s.id and r.done
                        and r.game_date = (s.starts_at at time zone v.timezone)::date)
  loop
    select * into strict g from public.sessions where id = x.id;
    v_open := now() >= g.general_open_at;
    -- Published only after it was open to everyone: one message, the first.
    v_kind := case when v_open and exists (select 1 from private.signup_notice_rounds
                                           where session_id = g.id and game_date = x.game_date)
                   then 'signup_reminder' else 'signup_opening' end;

    insert into private.signup_notice_rounds (session_id, game_date, done)
    values (g.id, x.game_date, v_open)
    on conflict (session_id, game_date) do update set done = excluded.done;

    v_body := private.signup_message_body(g, x.tz, v_kind);
    for v_player in select private.regulars_to_tell(g, x.game_date, v_kind) loop
      -- The first message is still waiting for the morning: this one replaces it.
      if v_kind = 'signup_reminder' then
        update public.discord_messages m set state = 'expired'
        from private.signup_notices n
        where n.session_id = g.id and n.game_date = x.game_date and n.profile_id = v_player
          and n.kind = 'signup_opening' and m.id = n.message_id and m.state = 'pending';
      end if;
      v_id := private.queue_discord_message(v_player, v_kind, v_body, g.starts_at);
      update public.discord_messages
      set next_attempt_at = private.waitlist_send_time(now(), g.starts_at, x.tz)
      where id = v_id
        and not (select waitlist_overnight from public.profiles where id = v_player);
      insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
      values (g.id, v_player, x.game_date, v_kind, v_id);
    end loop;
  end loop;
end;
$$;

create or replace function private.send_signup_messages()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_signup_messages')) then
    return;
  end if;
  perform private.drop_outdated_signup_messages();
  -- Before the regulars' part, which marks a session as done.
  perform private.tell_dms_signup_opened();
  perform private.tell_regulars_signup_opened();
end;
$$;

-- ---- Nobody calls the parts from outside ------------------------------------------------
revoke execute on function
  private.session_title(public.sessions, text),
  private.free_seats(public.sessions),
  private.waitlist_ready(public.signups, public.sessions),
  private.close_lapsed_offers(public.sessions, timestamptz, uuid),
  private.withdraw_extra_offers(public.sessions, text),
  private.seat_people_with_offers(public.sessions, text, uuid),
  private.waitlist_offer_body(public.sessions, text, timestamptz, text, boolean),
  private.offer_free_seats(public.sessions, text, int, uuid),
  private.seat_people_in_line(public.sessions, text, int, uuid),
  private.announce_open_seats(public.sessions, text, int),
  private.drop_outdated_signup_messages(),
  private.signup_dm_body(public.sessions, text, int, boolean, boolean),
  private.tell_dms_signup_opened(),
  private.signup_message_body(public.sessions, text, text),
  private.regulars_to_tell(public.sessions, date, text),
  private.tell_regulars_signup_opened()
from public, anon, authenticated;

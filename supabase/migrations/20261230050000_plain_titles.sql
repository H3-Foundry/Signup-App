-- =============================================================================
-- Session titles in Discord messages are shown exactly as typed
--
-- Channel posts, reminders and schedule messages already did this with
-- private.discord_plain(); waitlist, "signup is open" and "seat moved" messages
-- didn't, so a title like "The *Lost* Mine" came out formatted.
--
-- Three functions, copied unchanged except for discord_plain() around the title:
--   advance_waitlist()      from 20261230020000 (twice: v_title and v_clash)
--   send_signup_messages()  from 20261229010100 (twice)
--   lower_seat_cap()        from 20261227060000 (once)
-- create or replace keeps each function's permissions.
-- =============================================================================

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
  v_deadline timestamptz;
  v_free     int;
  v_told     int;
  v_title    text;
  v_message  uuid;
  v_sole     boolean;
  v_released int;
  v_clash    text;
  r          record;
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
  v_title := '"' || private.discord_plain(s.title) || '" ('
          || to_char(s.starts_at at time zone v_tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';

  -- The game was moved earlier: offers end earlier too.
  update public.waitlist_offers set expires_at = v_cutoff
  where session_id = s.id and outcome = 'open' and expires_at > v_cutoff;

  -- a. The offer's message can't be delivered: skip them for this seat. They
  --    keep their place in line. Not the caller: they're here right now.
  perform private.close_waitlist_offer(o.signup_id, 'unreachable')
  from public.waitlist_offers o
  join public.signups su on su.id = o.signup_id
  join public.discord_messages m on m.id = o.message_id
  where o.session_id = s.id and o.outcome = 'open' and m.state = 'failed'
    and su.player_id is distinct from p_actor;

  --    No answer in time: to the bottom of the line.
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

  select s.seat_cap
       - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
       - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open')
  into v_free;

  -- b. The DM lowered the cap below what is promised: withdraw the newest
  --    offers. Those players keep their place in line.
  for r in
    select o.signup_id, su.player_id
    from public.waitlist_offers o join public.signups su on su.id = o.signup_id
    where o.session_id = s.id and o.outcome = 'open'
    order by o.offered_at desc, su.waitlist_rank desc
    limit greatest(-v_free, 0)
  loop
    perform private.close_waitlist_offer(r.signup_id, 'closed');
    perform private.queue_waitlist_message(r.player_id, 'waitlist_withdrawn',
      'The seat held for you in ' || v_title || ' is no longer available: the DM reduced the '
      || 'number of seats. You keep your place on the waitlist.', s.starts_at, v_tz);
    v_free := v_free + 1;
  end loop;

  -- A released seat that was taken, or that the DM removed, is used up.
  update private.waitlist_released
  set seats = least(seats, greatest(v_free, 0))
  where session_id = s.id
  returning seats into v_released;
  v_released := coalesce(v_released, 0);

  -- Nobody can sign up yet. (least() ignores a null priority time.)
  if s.general_open_at is not null and now() < least(s.priority_open_at, s.general_open_at) then
    return;
  end if;

  if now() + make_interval(mins => c.min_offer_minutes) <= v_cutoff then
    -- c. Hold each free seat for the next eligible person in line. Someone
    --    whose character can't sign up right now is skipped, not removed.
    delete from private.waitlist_announcements where session_id = s.id;
    v_free := v_free - v_released;

    -- Someone with an open offer who has since turned automatic seating on,
    -- or no longer has a seat at the same time, is seated.
    for r in
      select su.id
      from public.waitlist_offers o
      join public.signups su on su.id = o.signup_id
      join public.characters ch on ch.id = su.character_id
      join public.campaigns ca on ca.id = s.campaign_id
      join public.campaign_statuses cs on cs.id = ca.status_id
      where o.session_id = s.id and o.outcome = 'open'
        and su.player_id is distinct from p_actor
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
        and cs.allows_signups
    loop
      perform private.seat_automatically(r.id, s, v_tz, v_title);
    end loop;

    while v_free > 0 loop
      select su.id, su.player_id into r
      from public.signups su
      join public.characters ch on ch.id = su.character_id
      join public.campaigns ca on ca.id = s.campaign_id
      join public.campaign_statuses cs on cs.id = ca.status_id
      where su.session_id = s.id and su.status = 'waitlist'
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
        and cs.allows_signups
        and not exists (select 1 from public.waitlist_offers o
                        where o.signup_id = su.id and o.outcome = 'open')
        and not private.skipped_for_now(su.id)
      order by su.waitlist_rank
      limit 1;
      exit when not found;

      -- Nobody else to offer it to: whoever was skipped doesn't count.
      select count(*) = 1 into v_sole from public.signups w
      where w.session_id = s.id and w.status = 'waitlist'
        and not private.skipped_for_now(w.id);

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
        values (s.id, v_released + v_free)
        on conflict (session_id) do update set seats = excluded.seats;
        exit;
      end if;

      if r.player_id is distinct from p_actor
         and private.seat_automatically(r.id, s, v_tz, v_title) then
        v_free := v_free - 1;
        continue;
      end if;

      v_clash := private.discord_plain(private.clashing_seat(r.player_id, s));
      v_deadline := private.offer_deadline(now(), s.starts_at, v_tz);
      v_message := private.queue_waitlist_message(r.player_id, 'waitlist_offer',
        'A seat has opened in ' || v_title || E'.\n'
        || 'It''s held for you until **'
        || to_char(v_deadline at time zone v_tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
        || '** (<t:' || extract(epoch from v_deadline)::bigint || E':R>).\n'
        || case when v_clash is null then '' else
             'You already have a seat in "' || v_clash || '" at that time, so you need to choose. '
             || E'Taking this seat gives up that one.\n' end
        || case when v_sole and v_clash is not null then
             'If you don''t answer by then, you stay in "' || v_clash
             || E'" and this seat opens to anyone.\n'
           when v_sole then
             E'If you don''t answer by then, the seat opens to anyone.\n'
           else
             'If you don''t answer by then, it''s offered to the next person and you move to the '
             || E'bottom of the waitlist.\n' end
        || private.session_link(s.id, 'Take it or leave the waitlist'),
        v_deadline, v_tz);
      insert into public.waitlist_offers (signup_id, session_id, expires_at, message_id)
      values (r.id, s.id, v_deadline, v_message);
      v_free := v_free - 1;
    end loop;
  else
    -- d. Past the cutoff: tell everyone waiting, once per opened seat.
    select seats into v_told from private.waitlist_announcements where session_id = s.id;
    -- A seat the only person waiting ignored isn't news to them.
    if v_free > greatest(coalesce(v_told, 0), v_released) then
      perform private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',
        'There''s an open seat in ' || v_title
        || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
        || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, v_tz)
      from public.signups su
      join public.characters ch on ch.id = su.character_id
      where su.session_id = s.id and su.status = 'waitlist'
        and private.can_sign_up_now(s, su.player_id)
        and ch.active and not ch.dm_blocked;
    end if;
    insert into private.waitlist_announcements (session_id, seats) values (s.id, greatest(v_free, 0))
    on conflict (session_id) do update set seats = excluded.seats;
  end if;
end;
$$;

create or replace function private.send_signup_messages()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x        record;
  p        record;
  v_round  private.signup_notice_rounds;
  v_open   boolean;   -- open to everyone
  v_kind   text;
  v_free   int;
  v_title  text;
  v_body   text;
  v_id     uuid;
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_signup_messages')) then
    return;
  end if;

  -- Waiting for the morning, but no longer true: they signed up or joined the
  -- waitlist, or the session was cancelled or moved to another date.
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

  -- Whoever runs it, once its signup is open to anyone. Before the regulars'
  -- part, which marks a session as done.
  for x in
    select s.id, s.starts_at, s.general_open_at, s.title, v.timezone as tz,
           (s.starts_at at time zone v.timezone)::date as game_date,
           pr.id as dm,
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
    v_free := x.game_date - (now() at time zone x.tz)::date;  -- days to go
    v_body := 'Signup is now open for your session "' || private.discord_plain(x.title) || '" ('
      || to_char(x.starts_at at time zone x.tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || E').\n'
      || case
           when x.early and not x.nobody then
             'Regulars can sign up now, and everyone else from '
             || to_char(x.general_open_at at time zone x.tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM') || E'.\n'
           when x.early then E'Nobody counts as a regular yet, so everyone can sign up now.\n'
           else E'Everyone can sign up now.\n'
         end
      || 'Reminder: you''re running it '
      || case v_free when 0 then 'today' when 1 then 'tomorrow' else 'in ' || v_free || ' days' end
      || E'.\n'
      || private.session_link(x.id, 'See who has signed up')
      || E'\nYou can turn these messages off on your profile.';
    v_id := private.queue_discord_message(x.dm, 'signup_dm', v_body, x.starts_at);
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), x.starts_at, x.tz)
    where id = v_id
      and not (select waitlist_overnight from public.profiles where id = x.dm);
    insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
    values (x.id, x.dm, x.game_date, 'signup_dm', v_id);
  end loop;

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
    declare
      s public.sessions;
    begin
      select * into strict s from public.sessions where id = x.id;
      select * into v_round from private.signup_notice_rounds
      where session_id = s.id and game_date = x.game_date;

      v_open := now() >= s.general_open_at;
      -- Published only after it was open to everyone: one message, the first.
      v_kind := case when v_open and v_round.session_id is not null
                     then 'signup_reminder' else 'signup_opening' end;

      insert into private.signup_notice_rounds (session_id, game_date, done)
      values (s.id, x.game_date, v_open)
      on conflict (session_id, game_date) do update set done = excluded.done;

      v_free := s.seat_cap
        - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
        - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open');
      v_title := '"' || private.discord_plain(s.title) || '" ('
              || to_char(s.starts_at at time zone x.tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';

      v_body := case
        when v_kind = 'signup_reminder' and v_free > 0 then
          'Reminder: you haven''t signed up for ' || v_title || E'.\n'
          || 'Signup is now open to everyone, and '
          || case when v_free = 1 then '1 seat is' else v_free || ' seats are' end || E' left.\n'
        when v_kind = 'signup_reminder' then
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
                  || to_char(s.general_open_at at time zone x.tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
                  || E'.\n' end
          || case when v_free > 0 then E'No seat is held for you, so sign up to get one.\n'
             when v_open then E'The table is already full, but you can join the waitlist.\n'
             else '' end
        end
        || private.session_link(s.id, case when v_free > 0 then 'Sign up' else 'Join the waitlist' end)
        || E'\nYou can turn these messages off on your profile.';

      for p in
        select pr.id
        from public.profiles pr
        where pr.notify_openings
          and not exists (select 1 from private.signup_notices n
                          where n.session_id = s.id and n.game_date = x.game_date
                            and n.profile_id = pr.id and n.kind = v_kind)
          and not exists (select 1 from public.signups su
                          where su.session_id = s.id and su.player_id = pr.id
                            and su.status in ('confirmed', 'waitlist'))
          -- not whoever runs it
          and pr.id is distinct from s.dm_id
          and not (s.dm_id is null and exists (
                select 1 from public.campaign_staff st
                where st.campaign_id = s.campaign_id and st.profile_id = pr.id))
          and (v_kind = 'signup_opening' or private.clashing_seat(pr.id, s) is null)
          -- no reminder for someone who gave up a seat or a place in line here
          and (v_kind = 'signup_opening' or not exists (
                select 1 from public.signups su
                where su.session_id = s.id and su.player_id = pr.id and su.status = 'cancelled'))
          and not private.is_banned(pr.id, s.campaign_id)
          and (select r.is_regular from private.regular_status(s.id, pr.id) r)
      loop
        -- The first message is still waiting for the morning: this one replaces it.
        if v_kind = 'signup_reminder' then
          update public.discord_messages m set state = 'expired'
          from private.signup_notices n
          where n.session_id = s.id and n.game_date = x.game_date and n.profile_id = p.id
            and n.kind = 'signup_opening' and m.id = n.message_id and m.state = 'pending';
        end if;
        v_id := private.queue_discord_message(p.id, v_kind, v_body, s.starts_at);
        update public.discord_messages
        set next_attempt_at = private.waitlist_send_time(now(), s.starts_at, x.tz)
        where id = v_id
          and not (select waitlist_overnight from public.profiles where id = p.id);
        insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
        values (s.id, p.id, x.game_date, v_kind, v_id);
      end loop;
    end;
  end loop;
end;
$$;

create or replace function public.lower_seat_cap(p_session_id uuid, p_cap int, p_signup_ids uuid[])
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  c         public.waitlist_settings;
  s         public.sessions;
  v_tz      text;
  v_first   int;
  v_moves   uuid[];
  v_message uuid;
  r         record;
begin
  -- Before the lock, so nobody else can hold up a session's signups.
  perform private.check_can_move_players(p_session_id);

  -- Everything that takes or frees a seat locks the session too.
  select * into s from public.sessions where id = p_session_id for update;
  perform private.check_can_move_players(p_session_id);
  if p_cap is null or p_cap < 1 or p_cap >= s.seat_cap then
    raise exception 'CAP_INVALID' using detail = format('from %s to %s', s.seat_cap, p_cap);
  end if;

  select coalesce(array_agg(o.signup_id order by o.place), '{}') into v_moves
  from private.seats_over_cap(p_session_id, p_cap) o;
  if v_moves is distinct from coalesce(p_signup_ids, '{}') then
    raise exception 'MOVES_CHANGED';
  end if;

  select * into strict c from public.waitlist_settings;
  select timezone into strict v_tz from public.venues where id = s.venue_id;
  select coalesce(min(waitlist_rank), 1) into v_first
  from public.signups where session_id = s.id and status = 'waitlist';

  -- To the front of the line. confirmed_at stays: it shows they had a seat
  -- after any earlier offer they let run out, so they get offers again.
  for r in select x.id, x.place from unnest(v_moves) with ordinality x(id, place) loop
    perform private.drop_seated_message(r.id);
    update public.signups
    set status = 'waitlist', waitlist_rank = v_first - cardinality(v_moves) + r.place::int - 1
    where id = r.id;
    insert into private.seat_moves (signup_id, from_cap) values (r.id, s.seat_cap)
    on conflict (signup_id) do update
      set from_cap = excluded.from_cap, message_id = null, moved_at = now();
  end loop;

  -- Withdraws offers there's no seat for any more (trigger advance_waitlist).
  update public.sessions set seat_cap = p_cap where id = s.id;

  -- Tell them. Someone moved earlier whose message is still waiting for the
  -- morning gets a new one instead, with today's numbers.
  for r in
    select su.id, su.player_id, sm.from_cap, sm.message_id, l.place
    from (select w.id, row_number() over (order by w.waitlist_rank) as place
          from public.signups w where w.session_id = s.id and w.status = 'waitlist') l
    join public.signups su on su.id = l.id
    join private.seat_moves sm on sm.signup_id = su.id
    left join public.discord_messages m on m.id = sm.message_id
    where su.id = any (v_moves) or (m.state = 'pending' and m.attempts = 0)
    order by l.place
  loop
    update public.discord_messages set state = 'expired' where id = r.message_id;
    -- Not queue_waitlist_message(): that one respects the switch for seat
    -- messages, and this one is always sent. For the same reason the kind
    -- doesn't start with "waitlist" (see drop_unwanted_messages).
    v_message := private.queue_discord_message(r.player_id, 'seat_moved',
      'The number of seats in "' || private.discord_plain(s.title) || '" ('
      || to_char(s.starts_at at time zone v_tz, 'FMDy, Mon FMDD, FMHH12:MI AM')
      || ') has been lowered from ' || r.from_cap || ' to ' || p_cap || E'.\n'
      || 'Your reservation has been moved to the waitlist. You''re now number ' || r.place || E' in line.\n'
      || case
           when now() + make_interval(mins => c.min_offer_minutes)
                > s.starts_at - make_interval(mins => c.cutoff_minutes)
             then 'If a seat opens, it''s first come, first served. '
           when r.place = 1 then 'If a seat opens, you''ll be next. '
           else 'If a seat opens, you''ll be offered it when it''s your turn. '
         end
      || private.session_link(s.id, 'See your place or leave the waitlist'),
      s.starts_at);
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), s.starts_at, v_tz)
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = r.player_id);
    update private.seat_moves set message_id = v_message where signup_id = r.id;
  end loop;

  return cardinality(v_moves);
end;
$$;

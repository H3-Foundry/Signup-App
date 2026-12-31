-- =============================================================================
-- Link wording in the waitlist messages that have buttons (owner decision,
-- 2026-12-31): "See the session here:" instead of "Take it or leave the
-- waitlist here:" and "See your place or leave the waitlist here:", which said
-- the same as the buttons right below. The link itself doesn't change.
--
-- Three functions, each with one changed text, marked "New:". Messages without
-- buttons keep their wording. Changes no data. Needs 20261231235500.
-- =============================================================================

-- From 20261231235000.
create or replace function private.waitlist_offer_body(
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
    -- New: the wording.
    || private.session_link(s.id, 'See the session');
$$;

-- From 20261231235000.
create or replace function private.announce_open_seats(s public.sessions, p_tz text, p_released int)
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
        -- New: the wording.
        || private.session_link(s.id, 'See the session'), s.starts_at, p_tz),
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

-- From 20261231230000.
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
      -- New: the wording.
      || private.session_link(s.id, 'See the session'),
      s.starts_at);
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), s.starts_at, v_tz)
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = r.player_id);
    perform private.with_buttons(v_message, r.id, 'leave');
    update private.seat_moves set message_id = v_message where signup_id = r.id;
  end loop;

  return cardinality(v_moves);
end;
$$;

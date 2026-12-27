-- =============================================================================
-- Lowering a seat cap below the number signed up (owner decisions, 2026-12-26)
--
--   * The DM is shown who would lose their seat, and confirms.
--   * Players who aren't regulars move first, latest seat first; regulars only
--     when nobody else is left.
--   * They go to the front of the waitlist, ahead of whoever was already
--     waiting: regulars first, then by who got their seat earliest.
--   * Each of them is told on Discord, even with "Tell me about my seats"
--     turned off. The message doesn't say how the players were picked.
--   * At night it waits until morning, like the other seat messages.
--
-- Until when a DM may do this isn't decided yet. For now: until the session
-- starts. The one place to change is private.check_can_move_players().
--
-- A plain UPDATE of seat_cap below the number signed up is still refused with
-- CAP_BELOW_CONFIRMED (private.check_seat_cap), so nobody loses a seat without
-- going through lower_seat_cap().
--
-- Needs 20261226230000_signup_messages_overnight (Discord messages, waitlist
-- offers and the regulars rule).
-- =============================================================================

-- ---- 1. Who was told -----------------------------------------------------------
-- The latest "your seat moved to the waitlist" message per signup, so one that
-- is still waiting for the morning can be corrected or dropped.
create table private.seat_moves (
  signup_id  uuid primary key references public.signups (id) on delete cascade,
  from_cap   int  not null,
  message_id uuid references public.discord_messages (id) on delete set null,
  moved_at   timestamptz not null default now()
);
create index seat_moves_message on private.seat_moves (message_id);
alter table private.seat_moves enable row level security;
revoke all on private.seat_moves from public, anon, authenticated;

-- They got a seat again, or left the waitlist, before the message went out.
create function private.drop_seat_moved_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages m set state = 'expired'
  from private.seat_moves sm
  where sm.signup_id = new.id and m.id = sm.message_id and m.state = 'pending';
  return null;
end;
$$;
create trigger drop_seat_moved_message
  after update of status on public.signups
  for each row
  when (old.status = 'waitlist' and new.status <> 'waitlist')
  execute function private.drop_seat_moved_message();

-- ---- 2. The rules ----------------------------------------------------------------
-- Error codes: NOT_ALLOWED, SESSION_NOT_FOUND, SESSION_NOT_OPEN, SESSION_STARTED
create function private.check_can_move_players(p_session_id uuid)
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
end;
$$;

-- The seats that don't fit under p_cap, in the order they'd have on the waitlist.
create function private.seats_over_cap(p_session_id uuid, p_cap int)
returns table (signup_id uuid, place int)
language sql
stable
set search_path = ''
as $$
  with seats as (
    select su.id, su.confirmed_at, su.created_at, r.is_regular,
           row_number() over (order by r.is_regular desc, su.confirmed_at, su.created_at, su.id) as keep_order
    from public.signups su
    cross join lateral private.regular_status(p_session_id, su.player_id) r
    where su.session_id = p_session_id and su.status = 'confirmed'
  )
  -- Regulars come first and then the earliest seats, both for keeping a seat
  -- and for the line, so one order serves both.
  select id, (keep_order - p_cap)::int
  from seats
  where keep_order > p_cap
  order by keep_order;
$$;

-- ---- 3. The list a DM confirms ------------------------------------------------------
create function public.preview_lower_seat_cap(p_session_id uuid, p_cap int)
returns table (signup_id uuid, place int, player_name text, character_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_can_move_players(p_session_id);
  return query
    select o.signup_id, o.place, p.display_name::text, c.name::text
    from private.seats_over_cap(p_session_id, p_cap) o
    join public.signups    su on su.id = o.signup_id
    join public.profiles   p  on p.id = su.player_id
    join public.characters c  on c.id = su.character_id
    order by o.place;
end;
$$;

-- ---- 4. Lower the cap and move them ----------------------------------------------------
-- p_signup_ids is the list the DM saw. If signups changed since, nothing
-- happens and MOVES_CHANGED tells the app to show the new list.
-- Error codes: those of check_can_move_players(), CAP_INVALID, MOVES_CHANGED
create function public.lower_seat_cap(p_session_id uuid, p_cap int, p_signup_ids uuid[])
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
      'The number of seats in "' || s.title || '" ('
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

revoke execute on function
  private.drop_seat_moved_message(),
  private.check_can_move_players(uuid),
  private.seats_over_cap(uuid, int)
  from public, anon, authenticated;
revoke execute on function public.preview_lower_seat_cap(uuid, int)      from public, anon;
revoke execute on function public.lower_seat_cap(uuid, int, uuid[])      from public, anon;
grant  execute on function public.preview_lower_seat_cap(uuid, int)      to authenticated, service_role;
grant  execute on function public.lower_seat_cap(uuid, int, uuid[])      to authenticated, service_role;

-- =============================================================================
-- Buttons in the Discord waitlist messages (owner decisions, 2026-12-31)
--
--   A seat is offered, or is open to anyone waiting:  Take the seat / No thanks
--   Moved to the waitlist, or a held seat withdrawn:  Leave the waitlist
--
-- "No thanks" and "Leave the waitlist" take the player off that waitlist at
-- once. Taking a seat while holding another at the same time asks first: switch,
-- or keep the other seat and leave this waitlist.
--
-- A tap goes from Discord to the Edge Function discord-buttons, which checks
-- Discord's signature and calls answer_waitlist_message(). That one uses the
-- same functions as the site (claim_seat, switch_seat, leave_waitlist), so every
-- rule about seats is the same.
--
-- Once a message's buttons are no use any more (time ran out, answered on the
-- site, the seat was taken, the game started), the sender takes them off the
-- message, at the next run of its timer (every minute).
--
-- Messages go out WITHOUT buttons until this row exists. Add it last, when
-- discord-buttons is deployed and Discord knows its address (supabase/README.md):
--   insert into private.settings (key, value) values ('discord_buttons', 'on');
-- To switch the buttons off for new messages, delete the row.
--
-- Changes no existing data. Needs 20261231220000.
-- =============================================================================

-- One row per message that has buttons.
create table private.message_buttons (
  message_id         uuid primary key references public.discord_messages (id) on delete cascade,
  signup_id          uuid not null references public.signups (id) on delete cascade,
  kind               text not null check (kind in ('offer', 'open_seat', 'leave')),
  -- Where Discord put the message. Empty until it's sent.
  channel_id         text,
  discord_message_id text,
  -- The other seat the player was asked about: "switch" gives up this one only.
  switch_from        uuid references public.signups (id) on delete set null,
  final_body         text,          -- what the message says once it's answered
  -- Taking the buttons off the message.
  removed_at         timestamptz,
  attempts           smallint not null default 0,
  next_attempt_at    timestamptz not null default now(),
  last_error         text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index message_buttons_signup on private.message_buttons (signup_id);
create index message_buttons_switch_from on private.message_buttons (switch_from)
  where switch_from is not null;
create index message_buttons_on_show on private.message_buttons (next_attempt_at)
  where discord_message_id is not null and removed_at is null;
alter table private.message_buttons enable row level security;
revoke all on private.message_buttons from public, anon, authenticated;
create trigger set_updated_at before update on private.message_buttons
  for each row execute function private.set_updated_at();

-- Gives a queued message its buttons. Returns the message's id, or null if the
-- player doesn't get these messages.
create function private.with_buttons(p_message_id uuid, p_signup_id uuid, p_kind text)
returns uuid
language sql
set search_path = ''
as $$
  insert into private.message_buttons (message_id, signup_id, kind)
  select p_message_id, p_signup_id, p_kind where p_message_id is not null
  returning message_id;
$$;

-- The buttons in Discord's own format. Type 1 is a row, type 2 a button; style 3
-- is green, 2 is gray. Discord sends custom_id back when the button is tapped.
create function private.button_components(p_message_id uuid, p_kind text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_array(jsonb_build_object('type', 1, 'components',
           jsonb_agg(jsonb_build_object('type', 2, 'style', b.style, 'label', b.label,
                                        'custom_id', b.action || ':' || p_message_id) order by b.n)))
  from (values ('offer',     1, 'take',   3, 'Take the seat'),
               ('offer',     2, 'no',     2, 'No thanks'),
               ('open_seat', 1, 'take',   3, 'Take the seat'),
               ('open_seat', 2, 'no',     2, 'No thanks'),
               ('leave',     1, 'leave',  2, 'Leave the waitlist'),
               ('switch',    1, 'switch', 3, 'Switch'),
               ('switch',    2, 'keep',   2, 'Keep my other seat')) b(kind, n, action, style, label)
  where b.kind = p_kind;
$$;

-- Are a message's buttons still of use?
create function private.buttons_work(p_message_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select b.final_body is null
     and su.status = 'waitlist' and s.status = 'published' and now() < s.starts_at
     and case b.kind
           when 'offer' then exists (
             select 1 from public.waitlist_offers o
             where o.message_id = b.message_id and o.outcome = 'open' and o.expires_at > now())
           when 'open_seat' then s.seat_cap
             > (select count(*) from public.signups c
                where c.session_id = s.id and c.status = 'confirmed')
             + (select count(*) from public.waitlist_offers o
                where o.session_id = s.id and o.outcome = 'open' and o.signup_id <> su.id)
           else true
         end
  from private.message_buttons b
  join public.signups su on su.id = b.signup_id
  join public.sessions s on s.id = su.session_id
  where b.message_id = p_message_id;
$$;

-- Messages whose buttons must go now. Gives up after 8 tries.
create function private.buttons_to_remove()
returns setof private.message_buttons
language sql
stable
set search_path = ''
as $$
  select b.* from private.message_buttons b
  where b.discord_message_id is not null and b.removed_at is null
    and b.attempts < 8 and b.next_attempt_at <= now()
    and not private.buttons_work(b.message_id);
$$;

-- From 20261231220000. Changed: three messages get buttons, marked "New:".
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
  v_told_at  timestamptz;
  v_messages uuid[];
  v_new      uuid[];
  v_dropped  int;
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
    -- New: with a "Leave the waitlist" button.
    perform private.with_buttons(private.queue_waitlist_message(r.player_id, 'waitlist_withdrawn',
      'The seat held for you in ' || v_title || ' is no longer available: the DM reduced the '
      || 'number of seats. You keep your place on the waitlist.', s.starts_at, v_tz), r.signup_id, 'leave');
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

  if now() < v_cutoff then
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
  end if;

  if now() + make_interval(mins => c.min_offer_minutes) <= v_cutoff then
    -- c. Hold each free seat for the next eligible person in line. Someone
    --    whose character can't sign up right now is skipped, not removed.
    delete from private.waitlist_announcements where session_id = s.id;
    v_free := v_free - v_released;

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
      -- Nor does anyone who can't sign up right now.
      select count(*) = 1 into v_sole from public.signups w
      join public.characters ch on ch.id = w.character_id
      where w.session_id = s.id and w.status = 'waitlist'
        and private.can_sign_up_now(s, w.player_id)
        and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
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
      perform private.with_buttons(v_message, r.id, 'offer');  -- New
      insert into public.waitlist_offers (signup_id, session_id, expires_at, message_id)
      values (r.id, s.id, v_deadline, v_message);
      v_free := v_free - 1;
    end loop;
  else
    -- Too late for an offer, but automatic seating needs no answer, so it
    -- goes on until the cutoff. First in line first, among those who chose it.
    if now() < v_cutoff then
      for r in
        select su.id
        from public.signups su
        join public.profiles p on p.id = su.player_id and p.waitlist_auto_seat
        join public.characters ch on ch.id = su.character_id
        join public.campaigns ca on ca.id = s.campaign_id
        join public.campaign_statuses cs on cs.id = ca.status_id
        where su.session_id = s.id and su.status = 'waitlist'
          and su.player_id is distinct from p_actor
          and private.can_sign_up_now(s, su.player_id)
          and ch.active and not ch.dm_blocked and ch.campaign_id = s.campaign_id
          and cs.allows_signups
          and not exists (select 1 from public.waitlist_offers o
                          where o.signup_id = su.id and o.outcome = 'open')
          and not private.skipped_for_now(su.id)
        order by su.waitlist_rank
      loop
        exit when v_free <= v_released;  -- a released seat is open to anyone
        if private.seat_automatically(r.id, s, v_tz, v_title) then
          v_free := v_free - 1;
        end if;
      end loop;
    end if;

    -- d. No time for an offer any more: tell everyone waiting, once per opened seat, and at
    --    most once every 10 minutes per session.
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
    if v_free <= greatest(v_told, v_released) then
      v_told := greatest(v_free, 0);
    -- nobody can take a seat while the campaign is paused. v_told stays,
    -- so they hear of it if the campaign resumes in time.
    elsif not exists (select 1 from public.campaigns ca
                      join public.campaign_statuses cs on cs.id = ca.status_id
                      where ca.id = s.campaign_id and cs.allows_signups) then
      null;
    elsif v_told_at is null or v_told_at <= now() - interval '10 minutes' then
      select coalesce(array_agg(q.id) filter (where q.id is not null), '{}') into v_new
      from (
        select private.with_buttons(private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',  -- New: with buttons
          'There''s an open seat in ' || v_title
          || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
          || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, v_tz),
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
  end if;
end;
$$;

-- From 20261230050000. Changed: the message gets a button, marked "New".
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
    perform private.with_buttons(v_message, r.id, 'leave');  -- New
    update private.seat_moves set message_id = v_message where signup_id = r.id;
  end loop;

  return cardinality(v_moves);
end;
$$;

-- The next two change what they take or return, so they are dropped first.
drop function public.claim_discord_messages(integer);
drop function public.finish_discord_message(uuid, smallint, text, text, integer);

-- From 20261231220000. Changed: also returns the buttons.
create function public.claim_discord_messages(p_limit integer default 10)
returns table (id uuid, discord_id text, body text, attempt smallint, components jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
begin
  -- Too late to be useful: never send an offer whose deadline has passed.
  update public.discord_messages m
  set state = 'expired'
  where m.state in ('pending', 'sending')
    and m.next_attempt_at <= now()
    and m.expires_at <= now();

  -- Out of tries (only reached when a sender died on the last one).
  update public.discord_messages m
  set state = 'failed', last_error = coalesce(m.last_error, 'no_result')
  where m.state = 'sending' and m.next_attempt_at <= now() and m.attempts >= 5;

  -- Nobody to send it to.
  update public.discord_messages m
  set state = 'failed', last_error = 'no_discord_id'
  from public.profiles p
  where p.id = m.profile_id and p.discord_id is null
    and m.state in ('pending', 'sending') and m.next_attempt_at <= now();

  -- A message about a changed game may have waited all night. Write it
  -- again, to fit the seats the player has now. A failure here must not stop
  -- the other messages, so then it goes out as it was.
  for r in
    select m.id, n.signup_id
    from public.discord_messages m
    join private.schedule_notices n on n.message_id = m.id
    where m.state in ('pending', 'sending') and m.next_attempt_at <= now()
      and m.kind in ('session_moved', 'session_restored')
    for update of m skip locked
  loop
    begin
      update public.discord_messages m
      set body = coalesce(private.schedule_message_body(r.signup_id), m.body)
      where m.id = r.id;
    exception when others then
      raise warning 'Could not refresh message %: %', r.id, sqlerrm;
    end;
  end loop;

  return query
  with due as (
    select m.id
    from public.discord_messages m
    where m.state in ('pending', 'sending') and m.next_attempt_at <= now()
    order by m.next_attempt_at, m.created_at
    limit greatest(1, least(p_limit, 50))
    for update skip locked
  )
  update public.discord_messages m
  set state = 'sending',
      attempts = m.attempts + 1,
      next_attempt_at = now() + interval '5 minutes'
  from due, public.profiles p
  where m.id = due.id and p.id = m.profile_id
  returning m.id, p.discord_id, m.body, m.attempts,
    -- New: only once the owner has connected the buttons to Discord.
    (select private.button_components(b.message_id, b.kind) from private.message_buttons b
     where b.message_id = m.id
       and exists (select 1 from private.settings where key = 'discord_buttons' and value = 'on'));
end;
$$;

-- From 20261222210000. Changed: also takes the message's place in Discord.
create function public.finish_discord_message(
  p_id                  uuid,
  p_attempt             smallint,
  p_outcome             text,                  -- 'sent' | 'retry' | 'failed'
  p_error               text default null,
  p_retry_after_seconds integer default null,  -- Discord's own wait time, if it gave one
  p_channel_id          text default null,      -- New: where Discord put it, for a
  p_discord_message_id  text default null      -- message with buttons
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_outcome is null or p_outcome not in ('sent', 'retry', 'failed') then
    raise exception 'BAD_OUTCOME';
  end if;
  update public.discord_messages
  set state = case
        when p_outcome = 'sent' then 'sent'
        when p_outcome = 'retry' and attempts < 5 then 'pending'
        else 'failed' end,
      sent_at = case when p_outcome = 'sent' then now() end,
      last_error = case when p_outcome = 'sent' then null else left(p_error, 200) end,
      -- Wait 1, 2, 4, 8 minutes, or longer if Discord asks for longer.
      next_attempt_at = case when p_outcome = 'retry'
        then now() + greatest(make_interval(mins => (2 ^ (attempts - 1))::int),
                              make_interval(secs => coalesce(p_retry_after_seconds, 0)))
        else next_attempt_at end
  where id = p_id and state = 'sending' and attempts = p_attempt;
  if not found then
    return false;
  end if;
  -- New: remember it, so the buttons can be removed later.
  if p_outcome = 'sent' and p_channel_id is not null and p_discord_message_id is not null then
    update private.message_buttons
    set channel_id = p_channel_id, discord_message_id = p_discord_message_id
    where message_id = p_id;
  end if;
  return true;
end;
$$;

revoke execute on function public.claim_discord_messages(integer) from public, anon, authenticated;
revoke execute on function public.finish_discord_message(uuid, smallint, text, text, integer, text, text)
  from public, anon, authenticated;
grant execute on function public.claim_discord_messages(integer) to service_role;
grant execute on function public.finish_discord_message(uuid, smallint, text, text, integer, text, text)
  to service_role;

-- From 20261231210000. Changed: also calls the sender when buttons must go.
create or replace function private.kick_discord_sender()
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_url  text;
  v_name text;
begin
  -- Quiet minutes cost nothing: only call the function when something is due.
  if not exists (select 1 from public.discord_messages
                 where state in ('pending', 'sending') and next_attempt_at <= now())
     and not exists (select 1 from private.channel_posts
                     where not skipped and state <> 'failed' and next_attempt_at <= now()
                       and body is distinct from sent_body)
     and not exists (select 1 from private.buttons_to_remove()) then  -- New
    return;
  end if;
  select value into v_url  from private.settings where key = 'project_url';
  select value into v_name from private.settings where key = 'sender_name';
  if v_url is null or v_name is null then
    return;
  end if;
  perform net.http_post(
    url := v_url || '/functions/v1/' || v_name,
    body := '{}'::jsonb,
    timeout_milliseconds := 5000);
end;
$$;

-- From 20261230080000. Changed: also reports buttons that can't be removed.
create or replace function private.find_problems()
returns table (key text, label text, detail text, blocks_alerts boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- Timed jobs. pg_cron doesn't exist on the plain Postgres of some tests.
  if to_regclass('cron.job') is not null then
    -- The newest 300 runs are about 50 minutes; reading them is quick.
    return query execute $q$
      with recent as (
        select r.jobid, r.status, r.return_message, r.start_time, r.runid
        from cron.job_run_details r order by r.runid desc limit 300
      ), jobs as (
        select m.jobname, m.label, m.max_gap, j.jobid, coalesce(j.active, false) as active,
               (select max(r.start_time) from recent r where r.jobid = j.jobid) as last_run
        from private.minute_jobs() m left join cron.job j on j.jobname = m.jobname
      )
      select 'job_stopped:' || j.jobname,
             'A timed job has stopped: ' || j.label,
             case when j.jobid is null then 'The job is missing.'
                  when not j.active then 'The job is switched off.'
                  else 'No recent run.' end,
             j.jobname in ('send-discord-messages', 'check-app')
      from jobs j
      where not j.active or j.last_run is null or j.last_run < now() - j.max_gap
      union all
      -- Three failures in a row: one can be bad luck.
      select 'job_failed:' || j.jobname,
             'A timed job keeps failing: ' || j.label,
             left(x.message, 500),
             j.jobname in ('send-discord-messages', 'check-app')
      from jobs j
      cross join lateral (
        select count(*) filter (where l.status = 'failed') as failed,
               (array_agg(l.return_message order by l.runid desc))[1] as message
        from (select * from recent r where r.jobid = j.jobid and r.status in ('succeeded', 'failed')
              order by r.runid desc limit 3) l
      ) x
      where j.active and x.failed = 3
    $q$;
  end if;

  return query
  select 'waitlist:' || e.session_id, 'A waitlist is stuck: ' || s.title, e.error, false
  from private.waitlist_errors e join public.sessions s on s.id = e.session_id
  where e.fails >= 3 and e.failed_at > now() - interval '10 minutes';

  -- Due for a while, but nobody picked them up.
  return query
  select 'messages_stuck', 'Discord messages aren''t being sent',
         x.n || ' waiting since ' || to_char(x.since at time zone private.home_timezone(), 'FMMon FMDD, FMHH12:MI AM'),
         true
  from (select count(*) as n, min(d.due) as since from (
          select m.next_attempt_at as due from public.discord_messages m
          where m.state in ('pending', 'sending') and m.next_attempt_at < now() - interval '10 minutes'
          union all
          select p.next_attempt_at from private.channel_posts p
          where not p.skipped and p.state <> 'failed' and p.body is distinct from p.sent_body
            and p.next_attempt_at < now() - interval '10 minutes') d) x
  where x.n > 0;

  -- The bot itself: a refused token, or no longer in the server (several
  -- players at once "share no server" with it). Over once a message arrives.
  -- Test messages don't count.
  return query
  select 'bot_refused', 'Discord doesn''t accept the bot', 'Wrong or withdrawn bot token (discord_bad_token)', true
  where exists (
    select 1 from public.discord_messages m
    where m.last_error = 'discord_bad_token' and m.updated_at > now() - interval '1 day'
      and not exists (select 1 from public.discord_messages ok where ok.sent_at > m.updated_at));
  return query
  select 'bot_out', 'The bot may have been removed from the Discord server',
         x.n || ' players share no server with it (discord_50278)', true
  from (select count(distinct m.profile_id) as n from public.discord_messages m
        where m.state = 'failed' and m.last_error = 'discord_50278'
          and m.kind <> 'test'
          and m.updated_at > now() - interval '1 day'
          and not exists (select 1 from public.discord_messages ok where ok.sent_at > m.updated_at)) x
  where x.n >= 3;

  -- Other failures. What a player can only fix themselves isn't one.
  return query
  select 'messages_failing', 'Discord messages are failing',
         count(*) || ' in the last day: ' || string_agg(distinct coalesce(m.last_error, 'unknown'), ', '), false
  from public.discord_messages m
  where m.updated_at > now() - interval '1 day'
    and (m.state = 'failed' or (m.state in ('pending', 'sending') and m.attempts >= 3))
    and coalesce(m.last_error, 'unknown') not in
        ('discord_10013', 'discord_50007', 'discord_50278', 'discord_bad_token', 'no_discord_id')
  having count(*) > 0;

  -- New: buttons that can't be removed from a message. 10003 and 10008: the
  -- conversation or message is gone, so there's nothing to remove.
  return query
  select 'buttons_failing', 'Old buttons can''t be removed from Discord messages',
         count(*) || ' in the last day: ' || string_agg(distinct coalesce(b.last_error, 'unknown'), ', '), false
  from private.message_buttons b
  where b.updated_at > now() - interval '1 day' and b.removed_at is null and b.attempts >= 3
    and b.last_error not in ('discord_10003', 'discord_10008', 'discord_50007', 'discord_50278', 'discord_bad_token')
  having count(*) > 0;

  -- 10008: somebody deleted the post in Discord.
  return query
  select 'post:' || p.id, 'The channel post for a game failed: ' || s.title, p.last_error, false
  from private.channel_posts p join public.sessions s on s.id = p.session_id
  where not p.skipped and p.state = 'failed' and s.starts_at > now()
    and p.last_error is distinct from 'discord_10008';
end;
$$;

-- ---- Taking buttons off, for the sender ----------------------------------------
-- Same idea as claim_discord_messages(): take a few, then report each result.

create function public.claim_button_removals(p_limit integer default 10)
returns table (id uuid, channel_id text, discord_message_id text, body text, attempt smallint)
language sql
security definer
set search_path = ''
as $$
  with due as (
    select b.message_id
    from private.message_buttons b
    where b.message_id in (select r.message_id from private.buttons_to_remove() r)
    order by b.next_attempt_at
    limit greatest(1, least(p_limit, 50))
    for update skip locked
  )
  update private.message_buttons b
  set attempts = b.attempts + 1, next_attempt_at = now() + interval '5 minutes'
  from due, public.discord_messages m
  where b.message_id = due.message_id and m.id = b.message_id
  returning b.message_id, b.channel_id, b.discord_message_id, coalesce(b.final_body, m.body), b.attempts;
$$;

create function public.finish_button_removal(
  p_id                  uuid,
  p_attempt             smallint,
  p_outcome             text,                  -- 'sent' | 'retry' | 'failed'
  p_error               text default null,
  p_retry_after_seconds integer default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_outcome is null or p_outcome not in ('sent', 'retry', 'failed') then
    raise exception 'BAD_OUTCOME';
  end if;
  update private.message_buttons
  set removed_at = case when p_outcome = 'sent' then now() end,
      last_error = case when p_outcome = 'sent' then null else left(p_error, 200) end,
      attempts = case when p_outcome = 'failed' then 8 else attempts end,
      next_attempt_at = now() + greatest(make_interval(mins => attempts),
                                         make_interval(secs => coalesce(p_retry_after_seconds, 0)))
  -- An answer in the meantime raises attempts: then this result is outdated,
  -- and the message is written once more, with the answer.
  where message_id = p_id and attempts = p_attempt and removed_at is null;
  return found;
end;
$$;

-- ---- A tap on a button ----------------------------------------------------------
-- Called by discord-buttons, after it checked that the tap comes from Discord.
-- p_discord_id is who tapped. Returns what the message should look like now:
-- {"content": text, "components": buttons}.
create function public.answer_waitlist_message(p_message_id uuid, p_discord_id text, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b         private.message_buttons;
  su        public.signups;
  s         public.sessions;
  v_body    text;
  v_title   text;
  v_claims  text := current_setting('request.jwt.claims', true);
  v_clash   record;
  v_other   text;
  v_code    text;
  v_final   text;
  v_problem text;
begin
  if p_action is null or p_action not in ('take', 'no', 'leave', 'switch', 'keep') then
    raise exception 'BAD_ACTION';
  end if;

  -- 1. The message, only if it was sent to this person. The lock makes two
  --    quick taps wait for each other.
  select mb.* into b
  from private.message_buttons mb
  join public.signups g on g.id = mb.signup_id
  join public.profiles p on p.id = g.player_id
  where mb.message_id = p_message_id and p.discord_id = p_discord_id
  for update of mb;
  if not found then
    return jsonb_build_object('content', 'These buttons don''t work any more.', 'components', '[]'::jsonb);
  end if;
  if b.final_body is not null then
    return jsonb_build_object('content', b.final_body, 'components', '[]'::jsonb);
  end if;

  select body into strict v_body from public.discord_messages where id = b.message_id;
  select * into strict su from public.signups where id = b.signup_id;
  select * into strict s from public.sessions where id = su.session_id;
  select '"' || private.discord_plain(s.title) || '" ('
         || to_char(s.starts_at at time zone v.timezone, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')'
  into strict v_title from public.venues v where v.id = s.venue_id;

  -- The first seat they hold at the same time, if any (as in clashing_seat()).
  select x.id, private.discord_plain(o.title) as title into v_clash
  from public.signups x join public.sessions o on o.id = x.session_id
  where x.player_id = su.player_id and x.status = 'confirmed'
    and o.status <> 'cancelled' and o.id <> s.id
    and tstzrange(o.starts_at, o.ends_at, '[)') && tstzrange(s.starts_at, s.ends_at, '[)')
  order by o.starts_at limit 1;

  if su.status = 'confirmed' then
    v_final := 'You have a seat in ' || v_title || E'.\n'
            || private.session_link(s.id, 'See or cancel your signup');
  elsif su.status = 'cancelled' then
    v_final := 'You''re not on the waitlist for ' || v_title || ' any more.';
  else
    -- 2. Do it as this player, through the same functions as the site. A
    --    refusal undoes everything in this block.
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', su.player_id, 'role', 'authenticated')::text, true);
    begin
      if p_action in ('no', 'leave', 'keep') then
        perform public.leave_waitlist(su.id);
        v_final := case when p_action = 'keep' and v_clash.id is not null
                     then 'You kept your seat in "' || v_clash.title || '" and left the waitlist for '
                     else 'You''ve left the waitlist for ' end || v_title || E'.\n'
                || private.session_link(s.id, 'If you change your mind, sign up');
      elsif p_action = 'switch' and v_clash.id = b.switch_from then
        perform public.switch_seat(v_clash.id, s.id, su.character_id);
        v_final := 'You have a seat in ' || v_title || '. You gave up your seat in "'
                || v_clash.title || E'".\n' || private.session_link(s.id, 'See or cancel your signup');
      else
        perform public.claim_seat(s.id, su.character_id);
        v_final := 'You have a seat in ' || v_title || E'.\n'
                || private.session_link(s.id, 'See or cancel your signup');
      end if;
    exception when others then
      v_code := sqlerrm;
      v_final := null;
    end;
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end if;

  -- 3. Done: the message says so, and its buttons go. The sender writes it once
  --    more a little later, in case Discord missed the answer to the tap.
  if v_final is not null then
    update private.message_buttons
    set final_body = v_final, attempts = attempts + 1, next_attempt_at = now() + interval '10 seconds'
    where message_id = b.message_id;
    return jsonb_build_object('content', v_final, 'components', '[]'::jsonb);
  end if;

  -- 4. They hold a seat at the same time: ask which one they want.
  if v_code = 'OVERLAPPING_SEAT' and v_clash.id is not null and private.buttons_work(b.message_id) then
    update private.message_buttons set switch_from = v_clash.id where message_id = b.message_id;
    return jsonb_build_object(
      'content', left(v_body, 1500) || E'\n\n**Switch games?** Switching gives up your seat in "' || v_clash.title
              || '". Keeping that seat takes you off this waitlist.',
      'components', private.button_components(b.message_id, 'switch'));
  end if;

  -- 5. Refused. Same sentences as the site (src/lib/messages.ts).
  v_other := case when v_clash.id is not null then ' You kept your other seat.' else '' end;
  v_problem := case
    when v_code = 'OFFER_EXPIRED' then
      'Your time to take this seat ran out, and it has gone to another player.' || v_other
    when v_code = 'OVERLAPPING_SEAT' and b.kind = 'offer' then
      'Your time to take this seat ran out.' || v_other
    when v_code in ('SESSION_FULL', 'OVERLAPPING_SEAT') then
      'Sorry, this session is full. Someone took the last seat.' || v_other
    when v_code = 'SEAT_HELD' then
      'The open seat is being held for someone on the waitlist.' || v_other
    when v_code = 'SESSION_STARTED' and now() < s.starts_at then
      'Your other game has already started, so you can''t switch. You kept your seat.'
    when v_code = 'SESSION_STARTED' then 'This session has already started.'
    when v_code in ('SESSION_NOT_OPEN', 'SESSION_NOT_FOUND') then 'This session isn''t open for signups.'
    when v_code = 'SIGNUPS_NOT_OPEN_YET' then 'Signups for this session haven''t opened for you yet.'
    when v_code = 'SIGNUP_UNAVAILABLE' then 'Unable to sign up, please contact an admin.'
    when v_code = 'CHARACTER_INVALID' then 'Your character for this game isn''t active any more.'
    when v_code = 'CHARACTER_BLOCKED' then
      'A DM blocked your character, so it can''t sign up. Contact the DM.'
    when v_code = 'CHARACTER_WRONG_CAMPAIGN' then 'Your character plays in a different campaign now.'
    when v_code = 'CAMPAIGN_NOT_OPEN' then 'This campaign isn''t taking signups right now.'
    when v_code = 'NOT_ON_WAITLIST' then 'You''re not on this waitlist any more.'
    else 'Something went wrong, and nothing was changed. Try again, or use the site.'
  end;
  if v_problem like 'Something went wrong%' then
    raise warning 'answer_waitlist_message(%, %): %', p_message_id, p_action, v_code;
  end if;
  v_final := left(v_body, 1800) || E'\n\n**' || v_problem || '**';
  if private.buttons_work(b.message_id) then
    return jsonb_build_object('content', v_final, 'components', private.button_components(b.message_id, b.kind));
  end if;
  -- Too late for this message: it stays like this, without buttons.
  update private.message_buttons
  set final_body = v_final, attempts = attempts + 1, next_attempt_at = now() + interval '10 seconds'
  where message_id = b.message_id;
  return jsonb_build_object('content', v_final, 'components', '[]'::jsonb);
end;
$$;

revoke execute on function private.with_buttons(uuid, uuid, text)       from public, anon, authenticated;
revoke execute on function private.button_components(uuid, text)        from public, anon, authenticated;
revoke execute on function private.buttons_work(uuid)                   from public, anon, authenticated;
revoke execute on function private.buttons_to_remove()                  from public, anon, authenticated;
revoke execute on function public.claim_button_removals(integer)        from public, anon, authenticated;
revoke execute on function public.finish_button_removal(uuid, smallint, text, text, integer)
  from public, anon, authenticated;
revoke execute on function public.answer_waitlist_message(uuid, text, text) from public, anon, authenticated;
grant execute on function public.claim_button_removals(integer)         to service_role;
grant execute on function public.finish_button_removal(uuid, smallint, text, text, integer) to service_role;
grant execute on function public.answer_waitlist_message(uuid, text, text) to service_role;

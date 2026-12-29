-- =============================================================================
-- A waitlist offer whose message can't be delivered (owner decision, 2026-12-29)
--
--   * When Discord refuses the message for good (the player blocks the bot, for
--     example) or it still fails after five tries, the offer ends within a
--     minute and the seat goes to the next person. Before, it stayed held until
--     its deadline and the player then dropped to the bottom of the line.
--   * The player keeps their place in line. They're tried again when a later
--     seat opens, not for this one.
--   * If nobody else is waiting, the seat opens to anyone, them included.
--
-- advance_waitlist() is the version from 20261226190000_early_signup with three
-- changes: step a, and skipped_for_now() twice in step c.
-- Needs 20261226190000_early_signup.
-- =============================================================================

alter table public.waitlist_offers drop constraint waitlist_offers_outcome_check;
alter table public.waitlist_offers add constraint waitlist_offers_outcome_check
  check (outcome in ('open', 'accepted', 'declined', 'expired', 'closed', 'seated', 'unreachable'));

-- Their last offer didn't reach them, and no seat has changed hands since: the
-- free seat is still the one they were skipped for.
create function private.skipped_for_now(p_signup_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((
    select last.outcome = 'unreachable' and not exists (
      select 1 from public.signups o
      where o.session_id = last.session_id and o.confirmed_at is not null
        and (o.confirmed_at > last.closed_at or o.cancelled_at > last.closed_at))
    from public.waitlist_offers last
    where last.signup_id = p_signup_id
    order by last.offered_at desc, last.closed_at desc
    limit 1), false);
$$;
revoke execute on function private.skipped_for_now(uuid) from public, anon, authenticated;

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
  v_title := '"' || s.title || '" ('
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

      v_clash := private.clashing_seat(r.player_id, s);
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

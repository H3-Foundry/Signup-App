-- Automatic seating works until the cutoff (owner decision, 2026-12-30). It used
-- to stop a few minutes earlier, together with new offers, which need time for an
-- answer. Only this function changes: a copy of its latest version with the
-- change marked "New:". No tables, columns, permissions or data.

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

  if now() < v_cutoff then  -- New: was only while there's time for a new offer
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
      insert into public.waitlist_offers (signup_id, session_id, expires_at, message_id)
      values (r.id, s.id, v_deadline, v_message);
      v_free := v_free - 1;
    end loop;
  else
    -- New: too late for an offer, but automatic seating needs no answer, so it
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
    elsif v_told_at is null or v_told_at <= now() - interval '10 minutes' then
      select coalesce(array_agg(q.id) filter (where q.id is not null), '{}') into v_new
      from (
        select private.queue_waitlist_message(su.player_id, 'waitlist_open_seat',
          'There''s an open seat in ' || v_title
          || E'. It''s first come, first served now, and it isn''t held for anyone.\n'
          || private.session_link(s.id, 'Take it or leave the waitlist'), s.starts_at, v_tz) as id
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

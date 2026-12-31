-- Six fixes from a general review. Only functions change: no tables, columns,
-- permissions or data. Every function is a copy of its latest version with the
-- change marked "New:".


-- 1. A ban, a character block and archiving also give up places in cancelled
--    games, so nobody is back in one when the DM restores it. The question
--    shown beforehand, the count and the message still name only games that are on.

create or replace function private.places_under_ban(p_player_id uuid, p_scope text, p_campaign_id uuid, p_dm_id uuid)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select su.id
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.player_id = p_player_id and su.status <> 'cancelled'
    -- New: a cancelled game counts whatever its date, because it can be restored on another one.
    and (s.status = 'cancelled' or s.starts_at > now())
    and private.ban_covers(p_scope, p_campaign_id, p_dm_id, s.campaign_id);
$$;

create or replace function private.places_of_character(p_character_id uuid)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select su.id
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.character_id = p_character_id and su.status <> 'cancelled'
    -- New: a cancelled game counts whatever its date, because it can be restored on another one.
    and (s.status = 'cancelled' or s.starts_at > now());
$$;

create or replace function private.remove_from_games(
  p_player_id  uuid,
  p_signup_ids uuid[],
  p_intro      text,
  p_ending     text
)
returns int
language plpgsql
set search_path = ''
as $$
declare
  r         record;
  v_count   int := 0;
  v_lines   text := '';
  v_first   timestamptz;
  v_last    timestamptz;
  v_tz      text;
  v_message uuid;
begin
  perform 1 from public.sessions
  where id in (select session_id from public.signups where id = any (p_signup_ids))
  order by id
  for update;

  for r in
    select su.id, su.session_id, s.title, s.starts_at, s.status as session_status, v.timezone
    from public.signups su
    join public.sessions s on s.id = su.session_id
    join public.venues v on v.id = s.venue_id
    where su.id = any (p_signup_ids) and su.status <> 'cancelled'
      and (s.status = 'cancelled' or s.starts_at > now())
    order by s.starts_at, s.id
  loop
    -- New: without this, a "game cancelled" message still waiting for the
    -- morning would be dropped along with the seat.
    if r.session_status = 'cancelled' then
      delete from private.schedule_notices where signup_id = r.id;
    end if;
    update public.signups
    set status = 'cancelled', cancelled_at = now(), waitlist_rank = null
    where id = r.id;
    perform private.close_waitlist_offer(r.id, 'closed');
    perform private.drop_seated_message(r.id);
    perform private.advance_waitlist(r.session_id);

    continue when r.session_status = 'cancelled';  -- New: they already know it's off
    v_count := v_count + 1;
    -- A draft isn't visible to players, so don't name it.
    if r.session_status = 'published' then
      v_first := coalesce(v_first, r.starts_at);
      v_tz := coalesce(v_tz, r.timezone);
      v_last := r.starts_at;
      if length(v_lines) < 1200 then
        v_lines := v_lines || '• ' || private.discord_plain(r.title) || ' ('
          || to_char(r.starts_at at time zone r.timezone, 'FMDy, Mon FMDD, FMHH12:MI AM') || E')\n';
      elsif v_lines not like '%• and more%' then
        v_lines := v_lines || E'• and more\n';
      end if;
    end if;
  end loop;

  if v_lines <> '' then
    v_message := private.queue_discord_message(p_player_id, 'signup_removed',
      p_intro || E'\n' || v_lines || p_ending, v_last);
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), v_first, v_tz)
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = p_player_id);
  end if;
  return v_count;
end;
$$;

create or replace function public.preview_ban(p_player_id uuid, p_scope text, p_campaign_id uuid default null)
returns table (title text, starts_at timestamptz, venue_timezone text, signup_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_can_ban(p_player_id, p_scope, p_campaign_id);
  return query
    select s.title, s.starts_at, v.timezone, su.status::text
    from private.places_under_ban(p_player_id, p_scope, p_campaign_id,
           case when p_scope = 'all_of_dm' then auth.uid() end) x(id)
    join public.signups  su on su.id = x.id
    join public.sessions s  on s.id = su.session_id
    join public.venues   v  on v.id = s.venue_id
    where s.status <> 'cancelled'  -- New
    order by s.starts_at, s.id;
end;
$$;

create or replace function public.preview_character_block(p_character_id uuid)
returns table (title text, starts_at timestamptz, venue_timezone text, signup_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (private.is_admin() or exists (
            select 1 from public.characters ch
            where ch.id = p_character_id and private.is_campaign_staff(ch.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  return query
    select s.title, s.starts_at, v.timezone, su.status::text
    from private.places_of_character(p_character_id) x(id)
    join public.signups  su on su.id = x.id
    join public.sessions s  on s.id = su.session_id
    join public.venues   v  on v.id = s.venue_id
    where s.status <> 'cancelled'  -- New
    order by s.starts_at, s.id;
end;
$$;

create or replace function public.preview_archive(p_player_id uuid)
returns table (title text, starts_at timestamptz, venue_timezone text, signup_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_can_archive(p_player_id);
  return query
    select s.title, s.starts_at, v.timezone, su.status::text
    from private.places_under_ban(p_player_id, 'global', null, null) x(id)
    join public.signups  su on su.id = x.id
    join public.sessions s  on s.id = su.session_id
    join public.venues   v  on v.id = s.venue_id
    where s.status <> 'cancelled'  -- New
    order by s.starts_at, s.id;
end;
$$;

-- 2. "It's back on" also names the new venue when the game moved while it was
--    cancelled.

create or replace function private.tell_schedule_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r         record;
  n         private.schedule_notices;
  v_new     public.venues;
  v_old     public.venues;
  v_title   text := '"' || private.discord_plain(new.title) || '"';
  v_unsent  boolean;
  v_quiet   boolean;   -- New: they may not know the venue saved last
  v_status  public.session_status;
  v_start   timestamptz;
  v_end     timestamptz;
  v_venue   uuid;
  v_place   text;
  v_tz      text;      -- before the change
  v_retimed boolean;
  v_until   timestamptz;
  v_kind    text;
  v_body    text;
  v_clashes text;
  v_message uuid;
begin
  -- A draft has no players, and a game that has started is over for this.
  if new.status = 'draft' or old.status = 'draft'
     or (old.starts_at <= now() and new.starts_at <= now()) then
    return null;
  end if;
  select * into strict v_new from public.venues where id = new.venue_id;
  select * into strict v_old from public.venues where id = old.venue_id;

  for r in
    select su.id, su.player_id, su.status, p.waitlist_overnight
    from public.signups su
    join public.profiles p on p.id = su.player_id
    where su.session_id = new.id and su.status <> 'cancelled'
    order by su.id
  loop
    -- A message about an earlier change that hasn't gone out is replaced by
    -- one about both. "sending" may have arrived, so it counts as told.
    select * into n from private.schedule_notices where signup_id = r.id;
    v_unsent := false;
    if n.message_id is not null then
      update public.discord_messages set state = 'expired'
      where id = n.message_id and state = 'pending' and attempts = 0;
      v_unsent := found;
    end if;
    -- New: nobody is told about changes to a cancelled game, so the venue they
    -- know is still the one from when it was cancelled.
    v_quiet := v_unsent or (old.status = 'cancelled' and n.signup_id is not null);
    v_status := case when v_unsent then n.from_status else old.status end;
    v_start  := case when v_unsent then n.from_start  else old.starts_at end;
    v_end    := case when v_unsent then n.from_end    else old.ends_at end;
    v_venue  := case when v_quiet  then n.from_venue  else old.venue_id end;
    v_place  := case when v_quiet  then n.from_place  else v_old.name end;
    v_tz     := case when v_unsent then n.from_tz     else v_old.timezone end;
    v_retimed := (new.starts_at, new.ends_at) is distinct from (v_start, v_end);

    v_kind := case
      when new.status = 'cancelled' and v_status = 'cancelled' then null  -- nothing they need to know yet
      when new.status = 'cancelled' then 'session_cancelled'
      when v_status = 'cancelled' then 'session_restored'
      when v_retimed or new.venue_id <> v_venue then 'session_moved'
    end;
    -- New: a cancelled game was changed. Remember the venue they know.
    if v_kind is null and new.status = 'cancelled' then
      insert into private.schedule_notices (signup_id, from_status, from_start, from_end, from_venue, from_place, from_tz)
      values (r.id, v_status, v_start, v_end, v_venue, v_place, v_tz)
      on conflict (signup_id) do nothing;
      continue;
    end if;
    -- A cancelled game that is moved: they still know the old time.
    v_until := case when v_kind = 'session_cancelled' then v_start else new.starts_at end;
    if v_kind is null or v_until <= now() then
      delete from private.schedule_notices where signup_id = r.id;
      continue;
    end if;

    if v_kind = 'session_cancelled' then
      v_body := v_title || ' on ' || private.game_time(v_start, v_end, v_tz)
        || E' has been cancelled.\n'
        || case when r.status = 'confirmed' then 'You had a seat in this game. '
                else 'You were on the waitlist for this game. ' end
        || 'You don''t need to do anything.';
    else
      v_body := case
          when v_kind = 'session_restored'
            then v_title || E' was cancelled, but it''s back on.\n**When:** '
                 || private.game_time(new.starts_at, new.ends_at, v_new.timezone) || E'\n'
          when v_retimed
            then v_title || E' has been rescheduled.\n**Old time:** '
                 || private.game_time(v_start, v_end, v_tz) || E'\n**New time:** '
                 || private.game_time(new.starts_at, new.ends_at, v_new.timezone) || E'\n'
          else v_title || E' has moved to another venue.\n**When:** '
                 || private.game_time(new.starts_at, new.ends_at, v_new.timezone) || E' (no change)\n' end
        || case when new.venue_id = v_venue then ''
           else '**Old venue:** ' || private.discord_plain(v_place) || E'\n**New venue:** '
                || private.discord_plain(v_new.name)
                || coalesce(', ' || private.discord_plain(nullif(btrim(v_new.address), '')), '') || E'\n' end
        || case when r.status = 'confirmed' then 'You still have your seat. '
                else 'You''re still on the waitlist. ' end;
      v_clashes := null;
      if r.status = 'confirmed' and (v_retimed or v_kind = 'session_restored') then
        select string_agg('• "' || private.discord_plain(o.title) || '", '
                 || private.game_time(o.starts_at, o.ends_at, ov.timezone) || '. '
                 || private.session_link(o.id, 'See or cancel it'), E'\n' order by o.starts_at, o.id)
        into v_clashes
        from (select s.* from public.signups su join public.sessions s on s.id = su.session_id
              where su.player_id = r.player_id and su.status = 'confirmed'
                and s.id <> new.id and s.status = 'published'
                and tstzrange(s.starts_at, s.ends_at, '[)') && tstzrange(new.starts_at, new.ends_at, '[)')
              order by s.starts_at, s.id limit 3) o
        join public.venues ov on ov.id = o.venue_id;
      end if;
      if v_clashes is null then
        v_body := v_body || case when r.status = 'confirmed'
            then 'If this ' || case when v_retimed or v_kind = 'session_restored' then 'time' else 'venue' end
                 || E' doesn''t work for you, please give up your seat so someone else can play.\n'
            else 'If this ' || case when v_retimed or v_kind = 'session_restored' then 'time' else 'venue' end
                 || E' doesn''t work for you, you can leave the waitlist.\n' end
          || private.session_link(new.id, case when r.status = 'confirmed'
               then 'See or cancel your signup' else 'See your place or leave the waitlist' end);
      else
        v_body := v_body || E'\n\n**You''re now signed up for two games at once.** Please review them and cancel one:\n'
          || '• ' || v_title || ', ' || private.game_time(new.starts_at, new.ends_at, v_new.timezone) || '. '
          || private.session_link(new.id, 'See or cancel it') || E'\n' || v_clashes;
      end if;
    end if;

    -- Not queue_waitlist_message(): that one respects the switch for seat
    -- messages. For the same reason the kind doesn't start with "waitlist".
    -- left(): a message can hold 2000 characters, and this must never stop the DM's save.
    v_message := private.queue_discord_message(r.player_id, v_kind, left(v_body, 2000), v_until);
    if not r.waitlist_overnight and least(v_start, new.starts_at) > now() + interval '1 day' then
      update public.discord_messages
      set next_attempt_at = private.waitlist_send_time(now(), v_until, v_new.timezone)
      where id = v_message;
    end if;

    insert into private.schedule_notices (signup_id, from_status, from_start, from_end, from_venue, from_place, from_tz, message_id)
    values (r.id, v_status, v_start, v_end, v_venue, v_place, v_tz, v_message)
    on conflict (signup_id) do update
      set from_status = excluded.from_status, from_start = excluded.from_start,
          from_end = excluded.from_end, from_venue = excluded.from_venue,
          from_place = excluded.from_place, from_tz = excluded.from_tz, message_id = excluded.message_id, updated_at = now();
  end loop;
  return null;
end;
$$;

-- 3. The rule "if only one person waits and they let an offer run out, the seat
--    opens to anyone" now ignores people on the waitlist who can't sign up
--    right now, for example because their character is inactive.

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
      -- New: nor does anyone who can't sign up right now.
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
    -- d. Past the cutoff: tell everyone waiting, once per opened seat, and at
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

-- 4. Attendance can be saved again after a player who was already marked has
--    moved their character to another campaign.

create or replace function public.save_attendance(p_session_id uuid, p_came uuid[], p_absent uuid[])
returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_came    uuid[] := coalesce(p_came, '{}');
  v_absent  uuid[] := coalesce(p_absent, '{}');
  v_all     uuid[] := v_came || v_absent;
  v_session public.sessions;
  v_sheet   uuid;
  n         int;
begin
  if not private.can_manage_session(p_session_id) then
    raise exception 'NOT_ALLOWED';
  end if;

  -- Players first, then the session (through the sheet's foreign key): the
  -- same lock order as claim_seat(), so the two can't deadlock.
  perform 1 from public.profiles where id = any (v_all) order by id for key share;

  select * into v_session from public.sessions where id = p_session_id;
  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;
  if v_session.status <> 'published' then
    raise exception 'SESSION_NOT_PUBLISHED';
  end if;
  if now() < v_session.starts_at then
    raise exception 'SESSION_NOT_STARTED';
  end if;

  if v_came && v_absent then
    raise exception 'ATTENDANCE_CONFLICT' using detail = 'a player is marked both ways';
  end if;

  select count(*) into n from public.signups
  where session_id = p_session_id and status = 'confirmed' and player_id <> all (v_all);
  if n > 0 then
    raise exception 'ATTENDANCE_INCOMPLETE' using detail = format('%s players with a seat are not marked', n);
  end if;

  -- Anyone else needs a character in the campaign, or (new) to be marked already.
  if exists (
    select 1 from unnest(v_all) x(player_id)
    where not exists (select 1 from public.characters c
                      where c.owner_id = x.player_id and c.campaign_id = v_session.campaign_id)
      and not exists (select 1 from public.attendance a
                      join public.attendance_sheets sh on sh.id = a.sheet_id
                      where sh.session_id = p_session_id and a.player_id = x.player_id)
  ) then
    raise exception 'ATTENDANCE_NOT_IN_CAMPAIGN';
  end if;

  -- The sheet row also makes two people saving at once take turns.
  insert into public.attendance_sheets (campaign_id, session_id, marked_by)
  values (v_session.campaign_id, p_session_id, auth.uid())
  on conflict (session_id) do update set marked_by = excluded.marked_by, marked_at = now()
  returning id into v_sheet;

  delete from public.attendance where sheet_id = v_sheet and player_id <> all (v_all);
  insert into public.attendance (sheet_id, player_id, came)
  select distinct v_sheet, x.player_id, x.player_id = any (v_came)
  from unnest(v_all) x(player_id)
  on conflict (sheet_id, player_id) do update set came = excluded.came
  where attendance.came <> excluded.came;
end;
$$;

-- 5. An imported character whose two classes add up to more than level 20 is
--    marked as an error, like other mistakes in the sheet. The check on the
--    table only runs at the very end, which stopped the player's first sign-in.

create or replace function private.attach_import_row_internal(p_import_id uuid, p_profile_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  r          public.character_import;
  v_campaign uuid;
  v_char     uuid;
  v_status   uuid;
  v_existing uuid;
  v_lvl1     int;
  v_sum      int := 0;
  v_warn     text[] := '{}';
begin
  select * into r from public.character_import where id = p_import_id for update;
  if not found or r.state = 'attached' then
    return coalesce(r.state, 'not_found');
  end if;

  begin
    if nullif(btrim(r.campaign_name), '') is not null then
      select id into v_campaign from public.campaigns
      where lower(name) = lower(btrim(r.campaign_name));
      if not found then
        raise exception 'campaign "%" not found', r.campaign_name;
      end if;
    end if;

    insert into public.characters (owner_id, name, species, campaign_id)
    values (p_profile_id, btrim(r.character_name), nullif(btrim(r.species), ''), v_campaign)
    returning id into v_char;

    if nullif(btrim(r.class1), '') is not null then
      -- If the 1st class level is blank, assume total minus 2nd class level.
      v_lvl1 := coalesce(r.class1_level, r.total_level - coalesce(r.class2_level, 0));
      if r.class1_level is null then
        v_warn := array_append(v_warn, '1st class level blank; derived from total level');
      end if;
      insert into public.character_classes (character_id, position, class_name, subclass, class_level)
      values (v_char, 1, btrim(r.class1), nullif(btrim(r.subclass1), ''), v_lvl1);
      v_sum := v_lvl1;
    end if;

    if nullif(btrim(r.class2), '') is not null then
      if r.class2_level is null then
        raise exception '2nd class given without a level';
      end if;
      insert into public.character_classes (character_id, position, class_name, subclass, class_level)
      values (v_char, 2, btrim(r.class2), nullif(btrim(r.subclass2), ''), r.class2_level);
      v_sum := v_sum + r.class2_level;
    end if;

    if v_sum > 20 then  -- New
      raise exception 'class levels add up to %, more than 20', v_sum;
    end if;

    if r.total_level is not null and r.total_level <> v_sum then
      v_warn := array_append(v_warn, format('sheet total level %s but class levels sum to %s', r.total_level, v_sum));
    end if;

    if lower(btrim(r.participation_status)) = 'inactive' then
      -- Owner decision 2026-12-16: Inactive in the sheet applies to the character in that
      -- campaign, not the player's participation.
      update public.characters set active = false where id = v_char;
    elsif nullif(btrim(r.participation_status), '') is not null then
      select id into v_status from public.participation_statuses
      where lower(label) = lower(btrim(r.participation_status))
         or key = lower(btrim(r.participation_status));
      if not found then
        v_warn := array_append(v_warn, format('unknown status "%s" not recorded', r.participation_status));
      elsif v_campaign is null then
        v_warn := array_append(v_warn, 'status not recorded: no campaign');
      else
        select participation_status_id into v_existing from public.campaign_players
        where campaign_id = v_campaign and player_id = p_profile_id;
        if not found then
          insert into public.campaign_players (campaign_id, player_id, participation_status_id)
          values (v_campaign, p_profile_id, v_status);
        elsif v_existing <> v_status then
          -- Two sheet rows (two characters) disagree for the same player and campaign:
          -- keep the first, flag this one.
          v_warn := array_append(v_warn, 'status differs from an earlier row for this player and campaign; earlier value kept');
        end if;
      end if;
    end if;

    update public.character_import
    set state = 'attached', attached_profile_id = p_profile_id, attached_character_id = v_char,
        attached_at = now(),
        message = nullif(array_to_string(v_warn, '; '), '')
    where id = p_import_id;
    return 'attached';

  exception when others then
    -- Everything inside this block is rolled back; record why.
    update public.character_import
    set state = 'error', message = sqlerrm
    where id = p_import_id;
    return 'error';
  end;
end;
$$;

-- 6. "You're running it tomorrow" counts from the moment the message goes out,
--    which can be the next morning.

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
  v_send   timestamptz;  -- New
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
    v_send := case when x.overnight then now()
                   else private.waitlist_send_time(now(), x.starts_at, x.tz) end;
    v_free := x.game_date - (v_send at time zone x.tz)::date;  -- days to go by then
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
    update public.discord_messages set next_attempt_at = v_send
    where id = v_id and not x.overnight;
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

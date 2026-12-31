-- Small fixes (owner decision, 2026-12-31). Functions and one trigger only: no
-- table and no saved row changes. Each function is a full copy of the one it
-- replaces; search for "New" to find what changed.
--   1. An open seat in the last hour isn't announced while the campaign is paused.
--   2. A player who moves their own character doesn't get a held message about
--      an earlier move by a DM.
--   3. A session that has started and is moved to a later time needs a valid DM,
--      as when it's published.
--   4. Blocking a character is refused if it has just left the DM's campaign.
--   5. A held "session moved" or "back on" message is written again just before
--      it's sent, so it fits the player's seats at that moment.
--   6. A session that has ended can't move to a future date: its players,
--      attendance and recap would come along. The pages offer a copy instead.
--      And an upcoming game with players can't move to a date in the past,
--      because after that slip it couldn't be moved back.

-- ---- 1. Open seats in a paused campaign ----------------------------------------------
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
    -- New: nobody can take a seat while the campaign is paused. v_told stays,
    -- so they hear of it if the campaign resumes in time.
    elsif not exists (select 1 from public.campaigns ca
                      join public.campaign_statuses cs on cs.id = ca.status_id
                      where ca.id = s.campaign_id and cs.allows_signups) then
      null;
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

-- ---- 2. A move the player has already answered --------------------------------------
create or replace function public.move_character(p_character_id uuid, p_campaign_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_char    public.characters;
  v_from    text;
  v_to      text;
  v_message uuid;
  v_from_id uuid;
  v_first   uuid;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  -- The lock every signup takes, so one can't slip in halfway.
  perform 1 from public.profiles
  where id = (select owner_id from public.characters where id = p_character_id)
  for no key update;
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;

  if not (v_char.owner_id = v_uid or private.is_admin()
          or (p_campaign_id is not null and v_char.campaign_id is not null
              and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  if v_char.dm_blocked then
    raise exception 'CHARACTER_BLOCKED';
  end if;
  if v_char.campaign_id is not distinct from p_campaign_id then
    raise exception 'SAME_CAMPAIGN';
  end if;
  if private.has_signups(p_character_id) then
    raise exception 'CHARACTER_HAS_SIGNUPS';
  end if;
  if p_campaign_id is not null and not private.campaign_takes_characters(p_campaign_id) then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;

  begin
    update public.characters set campaign_id = p_campaign_id where id = p_character_id;
  exception when unique_violation then
    raise exception 'NAME_TAKEN';
  end;

  if v_char.owner_id = v_uid then
    -- New: they know where it is now, so a message still waiting is outdated.
    update public.discord_messages m set state = 'expired'
    from private.character_move_notices n
    where n.character_id = p_character_id and m.id = n.message_id
      and m.state = 'pending' and m.attempts = 0;
    delete from private.character_move_notices where character_id = p_character_id;
  else
    -- An earlier move the player hasn't been told about yet: one message for
    -- both, from where the character was to where it is now.
    v_from_id := v_char.campaign_id;
    update public.discord_messages m set state = 'expired'
    from private.character_move_notices n
    where n.character_id = p_character_id and m.id = n.message_id
      and m.state = 'pending' and m.attempts = 0
    returning n.from_campaign_id into v_first;
    if found then
      v_from_id := v_first;
      if v_from_id is not distinct from p_campaign_id then
        delete from private.character_move_notices where character_id = p_character_id;
        return;  -- back where it was, and they never heard of it
      end if;
    end if;
    select name into v_from from public.campaigns where id = v_from_id;
    select name into v_to   from public.campaigns where id = p_campaign_id;
    v_message := private.queue_discord_message(v_char.owner_id, 'character_moved',
      'Your character **' || private.discord_plain(v_char.name) || '** was moved'
        || coalesce(' from ' || private.discord_plain(v_from), '')
        || coalesce(' to ' || private.discord_plain(v_to), ' and has no campaign for now') || '.',
      now() + interval '3 days');
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), now() + interval '3 days', private.home_timezone())
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = v_char.owner_id);
    insert into private.character_move_notices (character_id, message_id, from_campaign_id)
    values (p_character_id, v_message, v_from_id)
    on conflict (character_id) do update
      set message_id = excluded.message_id, from_campaign_id = excluded.from_campaign_id;
  end if;
end;
$$;

-- ---- 3. A started session moved to a later time --------------------------------------
create or replace function private.check_session_has_dm()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Only what someone does on the site: scripts and tests may set up anything.
  if auth.uid() is null or new.status <> 'published' or new.starts_at <= now() then
    return new;
  end if;
  -- New: "and old.starts_at > now()". A session that has started and is moved to
  -- a later time is checked like one that is published now.
  if tg_op = 'UPDATE' and old.status = 'published' and old.starts_at > now()
     and new.dm_id is not distinct from old.dm_id then
    return new;
  end if;
  if new.dm_id is null then
    if private.campaign_has_dm(new.campaign_id) then
      return new;
    end if;
  else
    -- The lock waits for a role change that is going on right now.
    perform 1 from public.profiles where id = new.dm_id and role in ('dm', 'admin') for share;
    if found then
      return new;
    end if;
  end if;
  raise exception 'NO_VALID_DM';
end;
$$;
-- New: starts_at.
create or replace trigger check_session_has_dm
  before insert or update of status, dm_id, starts_at on public.sessions
  for each row execute function private.check_session_has_dm();

-- ---- 4. Blocking a character that is moving away --------------------------------------
create or replace function public.set_character_dm_block(p_character_id uuid, p_blocked boolean)
returns public.characters
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_char public.characters;
begin
  select * into v_char from public.characters where id = p_character_id;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  if not (private.is_admin()
          or (v_char.campaign_id is not null and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  perform 1 from public.profiles where id = v_char.owner_id for no key update;
  -- New: the lock may have waited for a move, so look again where it is.
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  if not (private.is_admin()
          or (v_char.campaign_id is not null and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'CHARACTER_MOVED';
  end if;
  update public.characters
  set dm_blocked    = p_blocked,
      dm_blocked_by = auth.uid(),
      dm_blocked_at = now()
  where id = p_character_id
  returning * into v_char;
  if p_blocked then
    perform private.remove_from_games(v_char.owner_id,
      array(select private.places_of_character(v_char.id)),
      'A DM blocked your character ' || private.discord_plain(v_char.name)
        || ', so you no longer have a place in:',
      'If you have questions, please contact the DM.');
  end if;
  return v_char;
end;
$$;

-- ---- 5. Held messages about a changed game ------------------------------------------
-- New: the text of the message, from what the player was last told and how
-- things are now. Null when there's nothing to say. It was part of
-- tell_schedule_change(); the wording is the same.
create function private.schedule_message_body(p_signup_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  n          private.schedule_notices;
  p          public.signups;
  g          public.sessions;
  v_new      public.venues;
  v_title    text;
  v_restored boolean;
  v_retimed  boolean;
  v_body     text;
  v_clashes  text;
begin
  select * into n from private.schedule_notices where signup_id = p_signup_id;
  if not found then
    return null;
  end if;
  select * into strict p from public.signups where id = p_signup_id;
  select * into strict g from public.sessions where id = p.session_id;
  if p.status = 'cancelled' or g.status <> 'published' then
    return null;
  end if;
  select * into strict v_new from public.venues where id = g.venue_id;
  v_title := '"' || private.discord_plain(g.title) || '"';
  v_restored := n.from_status = 'cancelled';
  v_retimed := (g.starts_at, g.ends_at) is distinct from (n.from_start, n.from_end);

  v_body := case
      when v_restored
        then v_title || E' was cancelled, but it''s back on.\n**When:** '
             || private.game_time(g.starts_at, g.ends_at, v_new.timezone) || E'\n'
      when v_retimed
        then v_title || E' has been rescheduled.\n**Old time:** '
             || private.game_time(n.from_start, n.from_end, n.from_tz) || E'\n**New time:** '
             || private.game_time(g.starts_at, g.ends_at, v_new.timezone) || E'\n'
      else v_title || E' has moved to another venue.\n**When:** '
             || private.game_time(g.starts_at, g.ends_at, v_new.timezone) || E' (no change)\n' end
    || case when g.venue_id = n.from_venue then ''
       else '**Old venue:** ' || private.discord_plain(n.from_place) || E'\n**New venue:** '
            || private.discord_plain(v_new.name)
            || coalesce(', ' || private.discord_plain(nullif(btrim(v_new.address), '')), '') || E'\n' end
    || case when p.status = 'confirmed' then 'You still have your seat. '
            else 'You''re still on the waitlist. ' end;
  v_clashes := null;
  if p.status = 'confirmed' and (v_retimed or v_restored) then
    select string_agg('• "' || private.discord_plain(o.title) || '", '
             || private.game_time(o.starts_at, o.ends_at, ov.timezone) || '. '
             || private.session_link(o.id, 'See or cancel it'), E'\n' order by o.starts_at, o.id)
    into v_clashes
    from (select s.* from public.signups su join public.sessions s on s.id = su.session_id
          where su.player_id = p.player_id and su.status = 'confirmed'
            and s.id <> g.id and s.status = 'published'
            and tstzrange(s.starts_at, s.ends_at, '[)') && tstzrange(g.starts_at, g.ends_at, '[)')
          order by s.starts_at, s.id limit 3) o
    join public.venues ov on ov.id = o.venue_id;
  end if;
  if v_clashes is null then
    v_body := v_body || case when p.status = 'confirmed'
        then 'If this ' || case when v_retimed or v_restored then 'time' else 'venue' end
             || E' doesn''t work for you, please give up your seat so someone else can play.\n'
        else 'If this ' || case when v_retimed or v_restored then 'time' else 'venue' end
             || E' doesn''t work for you, you can leave the waitlist.\n' end
      || private.session_link(g.id, case when p.status = 'confirmed'
           then 'See or cancel your signup' else 'See your place or leave the waitlist' end);
  else
    v_body := v_body || E'\n\n**You''re now signed up for two games at once.** Please review them and cancel one:\n'
      || '• ' || v_title || ', ' || private.game_time(g.starts_at, g.ends_at, v_new.timezone) || '. '
      || private.session_link(g.id, 'See or cancel it') || E'\n' || v_clashes;
  end if;
  return left(v_body, 2000);  -- a message can hold 2000 characters
end;
$$;
revoke execute on function private.schedule_message_body(uuid) from public, anon, authenticated;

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
  v_quiet   boolean;   -- they may not know the venue saved last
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
    -- Nobody is told about changes to a cancelled game, so the venue they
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
    -- A cancelled game was changed. Remember the venue they know.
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
    end if;

    -- New: noted first, because the text is made from it.
    insert into private.schedule_notices (signup_id, from_status, from_start, from_end, from_venue, from_place, from_tz)
    values (r.id, v_status, v_start, v_end, v_venue, v_place, v_tz)
    on conflict (signup_id) do update
      set from_status = excluded.from_status, from_start = excluded.from_start,
          from_end = excluded.from_end, from_venue = excluded.from_venue,
          from_place = excluded.from_place, from_tz = excluded.from_tz, message_id = null, updated_at = now();
    if v_kind <> 'session_cancelled' then
      v_body := private.schedule_message_body(r.id);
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
    update private.schedule_notices set message_id = v_message where signup_id = r.id;
  end loop;
  return null;
end;
$$;

create or replace function public.claim_discord_messages(p_limit integer default 10)
returns table (id uuid, discord_id text, body text, attempt smallint)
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

  -- New: a message about a changed game may have waited all night. Write it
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
  returning m.id, p.discord_id, m.body, m.attempts;
end;
$$;

-- ---- 6. Ended sessions stay in the past -----------------------------------------------
create function private.check_ended_session()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Only what someone does on the site: scripts and tests may set up anything.
  if auth.uid() is null then
    return new;
  end if;
  if old.ends_at <= now() and new.starts_at > now() then
    raise exception 'SESSION_ENDED';
  end if;
  if old.starts_at > now() and new.starts_at <= now() and new.status = 'published'
     and exists (select 1 from public.signups where session_id = new.id and status <> 'cancelled') then
    raise exception 'DATE_PASSED';
  end if;
  return new;
end;
$$;
revoke execute on function private.check_ended_session() from public, anon, authenticated;

-- A draft has no players, so it can go anywhere.
create trigger check_ended_session
  before update of starts_at on public.sessions
  for each row
  when (old.status <> 'draft' and new.starts_at is distinct from old.starts_at)
  execute function private.check_ended_session();

-- =============================================================================
-- "Sign up" buttons in the Discord messages to regulars (owner decisions,
-- 2026-12-31)
--
--   Both messages get them: "signup is open" and the later reminder.
--   One button per character the player can use in that campaign:
--     seats free:  Sign up as Thorin / Sign up as Mira
--     table full:  Join the waitlist as Thorin / ...
--   No such character, or more than 5: no buttons, only the link to the site.
--   If the last seat goes before the tap, the message says so and offers the
--   waitlist. A seat in another game at the same time: asks to switch or keep it.
--
-- A tap goes through claim_seat(), join_waitlist() and switch_seat(), as on the
-- site, so every rule about seats is the same. The buttons are taken off once
-- the player has signed up or joined the waitlist, or the game has started, was
-- cancelled or moved to another time (the message still shows the old time).
--
-- Also: a message that waits for the morning is kept up to date, so its text
-- matches its buttons if the table fills up overnight.
--
-- The parts: 1. the table, 2. the buttons, 3. sending, 4. a tap, 5. the waitlist
-- buttons' tap function, which now shares three pieces with the new one.
--
-- BEFORE this migration, deploy the new version of the Edge Function
-- discord-buttons: the old one refuses these taps.
-- Changes no existing data. Needs 20261231235000.
-- =============================================================================

-- ---- 1. The table ---------------------------------------------------------------
-- These messages have no signup yet. The player is the one the message went to.
alter table private.message_buttons
  alter column signup_id drop not null,
  add column session_id uuid references public.sessions (id) on delete cascade,
  add column starts_at  timestamptz,       -- the time the message shows
  drop constraint message_buttons_kind_check,
  add constraint message_buttons_kind_check check (kind in ('offer', 'open_seat', 'leave', 'signup')),
  add constraint message_buttons_about check (case when kind = 'signup'
    then signup_id is null and session_id is not null and starts_at is not null
    else signup_id is not null and session_id is null and starts_at is null end);
create index message_buttons_session on private.message_buttons (session_id)
  where session_id is not null;

-- ---- 2. The buttons ----------------------------------------------------------------

-- One button per character. p_waitlist: "Join the waitlist" instead of "Sign up".
-- Null if there is no character to choose, or more than 5 (Discord's limit for a
-- row). Discord allows 80 characters on a button, so a very long name is cut.
create function private.signup_buttons(p_message_id uuid, p_waitlist boolean)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case when count(*) between 1 and 5 then
    jsonb_build_array(jsonb_build_object('type', 1, 'components',
      jsonb_agg(jsonb_build_object('type', 2, 'style', 3,
        'label', case when p_waitlist then 'Join the waitlist as ' else 'Sign up as ' end
                 || case when length(ch.name) > 50 then left(ch.name, 49) || '…' else ch.name end,
        'custom_id', case when p_waitlist then 'wait:' else 'signup:' end || b.message_id || ':' || ch.id)
        order by ch.name, ch.id)))
  end
  from private.message_buttons b
  join public.discord_messages m on m.id = b.message_id
  join public.sessions s on s.id = b.session_id
  join public.characters ch on ch.owner_id = m.profile_id and ch.campaign_id = s.campaign_id
    and ch.active and not ch.dm_blocked
  where b.message_id = p_message_id;
$$;

-- "Switch games?" The character goes along, so the next tap knows it.
create function private.signup_switch_buttons(p_message_id uuid, p_character_id uuid)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_array(jsonb_build_object('type', 1, 'components', jsonb_build_array(
    jsonb_build_object('type', 2, 'style', 3, 'label', 'Switch',
                       'custom_id', 'swap:' || p_message_id || ':' || p_character_id),
    jsonb_build_object('type', 2, 'style', 2, 'label', 'Keep my other seat',
                       'custom_id', 'stay:' || p_message_id || ':' || p_character_id))));
$$;

-- From 20261231230000. Changed: the first "when" is new, for these messages.
create or replace function private.buttons_work(p_message_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select b.final_body is null and s.status = 'published' and now() < s.starts_at
     and case
           when b.kind = 'signup' then b.starts_at = s.starts_at and not exists (
             select 1 from public.signups g
             where g.session_id = s.id and g.player_id = m.profile_id and g.status <> 'cancelled')
           when su.status <> 'waitlist' then false
           when b.kind = 'offer' then exists (
             select 1 from public.waitlist_offers o
             where o.message_id = b.message_id and o.outcome = 'open' and o.expires_at > now())
           when b.kind = 'open_seat' then s.seat_cap
             > (select count(*) from public.signups c
                where c.session_id = s.id and c.status = 'confirmed')
             + (select count(*) from public.waitlist_offers o
                where o.session_id = s.id and o.outcome = 'open' and o.signup_id <> su.id)
           else true
         end
  from private.message_buttons b
  join public.discord_messages m on m.id = b.message_id
  left join public.signups su on su.id = b.signup_id
  join public.sessions s on s.id = coalesce(b.session_id, su.session_id)
  where b.message_id = p_message_id;
$$;

-- ---- 3. Sending ------------------------------------------------------------------------

-- From 20261231233000. Changed: these messages have their own buttons, chosen
-- at the moment the message goes out.
create or replace function private.buttons_to_send(p_message_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case when b.kind = 'signup'
           then (select private.signup_buttons(b.message_id, private.free_seats(s) <= 0)
                 from public.sessions s where s.id = b.session_id)
           else private.button_components(b.message_id, b.kind) end
  from private.message_buttons b
  where b.message_id = p_message_id
    and exists (select 1 from private.settings where key = 'discord_buttons' and value = 'on');
$$;

-- Messages still waiting for the morning: write them again if something changed
-- (the seats left, the time), so that text and buttons agree.
create function private.refresh_signup_messages()
returns void
language plpgsql
set search_path = ''
as $$
begin
  update public.discord_messages m
  set body = private.signup_message_body(s, v.timezone, n.kind)
  from private.signup_notices n
  join public.sessions s on s.id = n.session_id
  join public.venues   v on v.id = s.venue_id
  where m.id = n.message_id and m.state = 'pending' and m.attempts = 0
    and n.kind in ('signup_opening', 'signup_reminder')
    and m.body is distinct from private.signup_message_body(s, v.timezone, n.kind);

  update private.message_buttons b set starts_at = s.starts_at
  from public.discord_messages m, public.sessions s
  where b.kind = 'signup' and m.id = b.message_id and s.id = b.session_id
    and m.state = 'pending' and m.attempts = 0 and b.starts_at <> s.starts_at;
end;
$$;

-- From 20261231235000. Changed: one new step.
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
  perform private.refresh_signup_messages();  -- New.
  -- Before the regulars' part, which marks a session as done.
  perform private.tell_dms_signup_opened();
  perform private.tell_regulars_signup_opened();
end;
$$;

-- From 20261231235000. Changed: one statement, marked "New:".
create or replace function private.tell_regulars_signup_opened()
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
      -- New: the buttons.
      insert into private.message_buttons (message_id, kind, session_id, starts_at)
      select v_id, 'signup', g.id, g.starts_at where v_id is not null;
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

-- ---- 4. A tap on one of these buttons ------------------------------------------------------

-- The first seat a player holds at the same time as this session, if any. Like
-- clashing_seat(), which only gives the title.
create function private.clashing_signup(p_player_id uuid, s public.sessions)
returns table (id uuid, title text)
language sql
stable
set search_path = ''
as $$
  select x.id, private.discord_plain(o.title)
  from public.signups x join public.sessions o on o.id = x.session_id
  where x.player_id = p_player_id and x.status = 'confirmed'
    and o.status <> 'cancelled' and o.id <> s.id
    and tstzrange(o.starts_at, o.ends_at, '[)') && tstzrange(s.starts_at, s.ends_at, '[)')
  order by o.starts_at limit 1;
$$;

-- What to say when a tap is refused, for the reasons any button can meet. Same
-- sentences as the site (src/lib/messages.ts).
create function private.tap_refusal(p_code text, s public.sessions)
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
    when p_code = 'SIGNUPS_NOT_OPEN_YET' then 'Signups for this session haven''t opened for you yet.'
    when p_code = 'SIGNUP_UNAVAILABLE' then 'Unable to sign up, please contact an admin.'
    when p_code = 'CHARACTER_INVALID' then 'Your character for this game isn''t active any more.'
    when p_code = 'CHARACTER_BLOCKED' then
      'A DM blocked your character, so it can''t sign up. Contact the DM.'
    when p_code = 'CHARACTER_WRONG_CAMPAIGN' then 'Your character plays in a different campaign now.'
    when p_code = 'CAMPAIGN_NOT_OPEN' then 'This campaign isn''t taking signups right now.'
    else 'Something went wrong, and nothing was changed. Try again, or use the site.'
  end;
$$;

-- Called by discord-buttons, after it checked that the tap comes from Discord.
-- p_discord_id is who tapped. Returns what the message should look like now:
-- {"content": text, "components": buttons}.
-- p_action: signup, wait (join the waitlist), swap (switch games), stay (keep
-- the other seat).
create function public.answer_signup_message(
  p_message_id uuid, p_discord_id text, p_action text, p_character_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b          private.message_buttons;
  s          public.sessions;
  su         public.signups;
  v_player   uuid;
  v_body     text;
  v_title    text;
  v_claims   text := current_setting('request.jwt.claims', true);
  v_clash    record;
  v_code     text;
  v_final    text;
  v_problem  text;
  v_waitlist boolean;   -- which buttons to show after a refusal
  v_buttons  jsonb;
begin
  if p_action is null or p_action not in ('signup', 'wait', 'swap', 'stay') then
    raise exception 'BAD_ACTION';
  end if;

  -- 1. The message, only if it was sent to this person. The lock makes two
  --    quick taps wait for each other.
  select mb.* into b
  from private.message_buttons mb
  join public.discord_messages m on m.id = mb.message_id
  join public.profiles p on p.id = m.profile_id
  where mb.message_id = p_message_id and mb.kind = 'signup' and p.discord_id = p_discord_id
  for update of mb;
  if not found then
    return jsonb_build_object('content', 'These buttons don''t work any more.', 'components', '[]'::jsonb);
  end if;
  if b.final_body is not null then
    return jsonb_build_object('content', b.final_body, 'components', '[]'::jsonb);
  end if;

  select profile_id, body into strict v_player, v_body from public.discord_messages where id = b.message_id;
  select * into strict s from public.sessions where id = b.session_id;
  select private.session_title(s, v.timezone) into strict v_title from public.venues v where v.id = s.venue_id;
  select * into v_clash from private.clashing_signup(v_player, s);
  select * into su from public.signups
  where session_id = s.id and player_id = v_player and status <> 'cancelled';

  -- 2. Do it as this player, through the same functions as the site. A refusal
  --    undoes everything in this block. Already in (on the site, or through the
  --    other message): nothing to do, step 3 says so.
  if su.id is null then
    if s.status = 'published' and s.starts_at <> b.starts_at then
      v_final := 'This game has moved. It''s now ' || v_title || E'.\n' || private.session_link(s.id, 'Sign up');
    elsif p_action = 'stay' then
      v_final := case when v_clash.id is null then 'You didn''t sign up for '
                   else 'You kept your seat in "' || v_clash.title || '" and didn''t sign up for ' end
              || v_title || E'.\n' || private.session_link(s.id, 'If you change your mind, sign up');
    else
      perform set_config('request.jwt.claims',
        jsonb_build_object('sub', v_player, 'role', 'authenticated')::text, true);
      begin
        if p_action = 'wait' then
          su := public.join_waitlist(s.id, p_character_id);
        elsif p_action = 'swap' and v_clash.id = b.switch_from then
          su := public.switch_seat(v_clash.id, s.id, p_character_id);
        else
          su := public.claim_seat(s.id, p_character_id);
        end if;
      exception when others then
        v_code := sqlerrm;
        su := null;
      end;
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
  end if;

  -- 3. Done: the message says so, and its buttons go. The sender writes it once
  --    more a little later, in case Discord missed the answer to the tap.
  if su.id is not null then
    v_final := case when su.status = 'confirmed' then 'You have a seat in '
                 else 'You''re number ' || (select count(*) from public.signups w
                        where w.session_id = s.id and w.status = 'waitlist'
                          and w.waitlist_rank <= su.waitlist_rank) || ' on the waitlist for ' end
            || v_title
            || coalesce((select ' as ' || private.discord_plain(ch.name)
                         from public.characters ch where ch.id = su.character_id), '') || '.'
            || case when p_action = 'swap' and su.status = 'confirmed' and v_clash.id is not null
                         and exists (select 1 from public.signups o where o.id = v_clash.id and o.status = 'cancelled')
                 then ' You gave up your seat in "' || v_clash.title || '".' else '' end || E'\n'
            || private.session_link(s.id, case when su.status = 'confirmed'
                 then 'See or cancel your signup' else 'See your place or leave the waitlist' end);
  end if;
  if v_final is not null then
    update private.message_buttons
    set final_body = v_final, attempts = attempts + 1, next_attempt_at = now() + interval '10 seconds'
    where message_id = b.message_id;
    return jsonb_build_object('content', v_final, 'components', '[]'::jsonb);
  end if;

  -- 4. They hold a seat at the same time: ask which one they want. Not if the
  --    table is full, because then there's nothing to switch to.
  if v_code = 'OVERLAPPING_SEAT' and v_clash.id is not null
     and (p_action <> 'swap' or v_clash.id is distinct from b.switch_from)
     and private.free_seats(s) > 0 and private.buttons_work(b.message_id) then
    update private.message_buttons set switch_from = v_clash.id where message_id = b.message_id;
    return jsonb_build_object(
      'content', left(v_body, 1500) || E'\n\n**Switch games?** You already have a seat in "' || v_clash.title
              || '" at that time. Switching gives up that seat.',
      'components', private.signup_switch_buttons(b.message_id, p_character_id));
  end if;

  -- 5. Refused.
  v_waitlist := private.free_seats(s) <= 0;
  if v_code = 'OVERLAPPING_SEAT' and not v_waitlist then
    v_problem := 'You have more than one seat at that time. Cancel one on the site first.';
  elsif v_code in ('SESSION_FULL', 'SEAT_HELD', 'OVERLAPPING_SEAT') then
    v_waitlist := true;
    v_problem := 'Sorry, this session is full now.'
              || case when v_clash.id is not null then ' You kept your other seat.' else '' end
              || ' You can join the waitlist.';
  elsif v_code = 'SEATS_AVAILABLE' then
    v_waitlist := false;
    v_problem := 'A seat just opened, so you can sign up instead of waiting.';
  else
    v_problem := private.tap_refusal(v_code, s);
  end if;
  if v_problem like 'Something went wrong%' then
    raise warning 'answer_signup_message(%, %): %', p_message_id, p_action, v_code;
  end if;
  v_final := left(v_body, 1800) || E'\n\n**' || v_problem || '**';
  if private.buttons_work(b.message_id) then
    v_buttons := private.signup_buttons(b.message_id, v_waitlist);
  end if;
  -- Too late for this message, or no character left: it stays like this,
  -- without buttons.
  if v_buttons is null then
    update private.message_buttons
    set final_body = v_final, attempts = attempts + 1, next_attempt_at = now() + interval '10 seconds'
    where message_id = b.message_id;
  end if;
  return jsonb_build_object('content', v_final, 'components', coalesce(v_buttons, '[]'::jsonb));
end;
$$;

-- ---- 5. A tap on a waitlist button -----------------------------------------------------------
-- From 20261231230000. No change for players: the title, the seat at the same
-- time and the common refusals now come from functions shared with part 4.
create or replace function public.answer_waitlist_message(p_message_id uuid, p_discord_id text, p_action text)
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
  -- New: these two come from shared functions.
  select private.session_title(s, v.timezone) into strict v_title from public.venues v where v.id = s.venue_id;
  select * into v_clash from private.clashing_signup(su.player_id, s);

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

  -- 5. Refused.
  v_other := case when v_clash.id is not null then ' You kept your other seat.' else '' end;
  -- New: the sentences any tap can get are in tap_refusal().
  v_problem := case
    when v_code = 'OFFER_EXPIRED' then
      'Your time to take this seat ran out, and it has gone to another player.' || v_other
    when v_code = 'OVERLAPPING_SEAT' and b.kind = 'offer' then
      'Your time to take this seat ran out.' || v_other
    when v_code in ('SESSION_FULL', 'OVERLAPPING_SEAT') then
      'Sorry, this session is full. Someone took the last seat.' || v_other
    when v_code = 'SEAT_HELD' then
      'The open seat is being held for someone on the waitlist.' || v_other
    when v_code = 'NOT_ON_WAITLIST' then 'You''re not on this waitlist any more.'
    else private.tap_refusal(v_code, s)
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

-- ---- Nobody calls the parts from outside ------------------------------------------------------
revoke execute on function
  private.signup_buttons(uuid, boolean),
  private.signup_switch_buttons(uuid, uuid),
  private.refresh_signup_messages(),
  private.clashing_signup(uuid, public.sessions),
  private.tap_refusal(text, public.sessions),
  public.answer_signup_message(uuid, text, text, uuid)
from public, anon, authenticated;
grant execute on function public.answer_signup_message(uuid, text, text, uuid) to service_role;

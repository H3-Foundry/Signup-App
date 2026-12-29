-- =============================================================================
-- Tell players when a game is cancelled or moved (owner decisions, 2026-12-29)
--
--   * Cancelled: everyone with a seat or a waitlist place gets a private message
--     naming the game and its date.
--   * Moved to another start or end time, or to another venue: the same people
--     get the old and the new time or venue, are told they still have their place, and get a link to give it up.
--   * Published again after a cancellation: they're told it's back on.
--   * Someone who now has seats in two games at once is told so in that same
--     message, with links to both. Nobody is taken out of a game automatically.
--   * Sent at once, even at night, if the game (old or new time) is within a
--     day. Otherwise messages made between 10 PM and 9 AM wait for 9 AM, unless
--     the player chose to get messages overnight.
--   * Always sent, also with seat messages turned off, like the message about a
--     lowered seat cap.
--   * Several changes before a message has gone out give one message, about the
--     difference with what the player last knew; none if nothing changed after all.
--   * preview_session_clashes(): the players a new time would give two seats at
--     once, so the site can ask the DM to confirm first.
--
-- Not included: a change of table only, and games that have started.
-- New error codes: none.
-- Needs 20261227060000_lower_seat_cap and 20261229050000_archive_players.
-- =============================================================================

-- ---- 1. What each player was last told --------------------------------------------
-- from_*: how the game was before the change the message is about.
create table private.schedule_notices (
  signup_id   uuid primary key references public.signups(id) on delete cascade,
  from_status public.session_status not null,
  from_start  timestamptz not null,
  from_end    timestamptz not null,
  from_venue  uuid not null,          -- only compared, so no foreign key
  from_place  text not null,          -- that venue's name and time zone then
  from_tz     text not null,
  message_id  uuid references public.discord_messages(id) on delete set null,
  updated_at  timestamptz not null default now()
);
create index schedule_notices_message on private.schedule_notices (message_id);
alter table private.schedule_notices enable row level security;
revoke all on private.schedule_notices from public, anon, authenticated;

-- "Sat, Jan 9, 5:00 PM to 9:00 PM"
create function private.game_time(p_start timestamptz, p_end timestamptz, p_timezone text)
returns text
language sql
stable
set search_path = ''
as $$
  select to_char(p_start at time zone p_timezone, 'FMDy, Mon FMDD, FMHH12:MI AM')
      || ' to ' || to_char(p_end at time zone p_timezone, 'FMHH12:MI AM');
$$;

-- ---- 2. The messages ----------------------------------------------------------------
create function private.tell_schedule_change()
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
    v_status := case when v_unsent then n.from_status else old.status end;
    v_start  := case when v_unsent then n.from_start  else old.starts_at end;
    v_end    := case when v_unsent then n.from_end    else old.ends_at end;
    v_venue  := case when v_unsent then n.from_venue  else old.venue_id end;
    v_place  := case when v_unsent then n.from_place  else v_old.name end;
    v_tz     := case when v_unsent then n.from_tz     else v_old.timezone end;
    v_retimed := (new.starts_at, new.ends_at) is distinct from (v_start, v_end);

    v_kind := case
      when new.status = 'cancelled' and v_status = 'cancelled' then null  -- nothing they need to know yet
      when new.status = 'cancelled' then 'session_cancelled'
      when v_status = 'cancelled' then 'session_restored'
      when v_retimed or new.venue_id <> v_venue then 'session_moved'
    end;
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

-- Triggers fire in name order: this one comes before "advance_waitlist", so a
-- player hears about the new time before anything about a seat at that time.
create trigger a_tell_schedule_change
  after update of status, starts_at, ends_at, venue_id on public.sessions
  for each row
  when (old.status is distinct from new.status or old.starts_at is distinct from new.starts_at
        or old.ends_at is distinct from new.ends_at or old.venue_id is distinct from new.venue_id)
  execute function private.tell_schedule_change();

-- Gave up their place before the message went out: they don't need it. Moved to
-- the waitlist (a lower seat cap, often saved together with the new time): it
-- must not say they still have their seat. Another message explains the move.
create function private.fix_schedule_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages m
  set state = case when new.status = 'cancelled' then 'expired' else m.state end,
      body  = case when new.status = 'cancelled' then m.body
                   else regexp_replace(m.body, '^You still have your seat\.[^\n]*\n', '', 'n') end
  from private.schedule_notices n
  where n.signup_id = new.id and m.id = n.message_id and m.state = 'pending' and m.attempts = 0;
  return null;
end;
$$;
create trigger fix_schedule_message
  after update of status on public.signups
  for each row
  when ((new.status = 'cancelled' and old.status <> 'cancelled')
        or (new.status = 'waitlist' and old.status = 'confirmed'))
  execute function private.fix_schedule_message();

-- ---- 3. The DM's warning ----------------------------------------------------------------
-- Players with a seat here who also have one in another published game at the
-- proposed time. Only games they don't already overlap with today.
create function public.preview_session_clashes(p_session_id uuid, p_starts_at timestamptz, p_ends_at timestamptz)
returns table (signup_id uuid, player_name text, other_session_id uuid, other_title text,
               other_campaign text, other_starts_at timestamptz, other_ends_at timestamptz,
               other_timezone text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.can_manage_session(p_session_id) then
    raise exception 'NOT_ALLOWED';
  end if;
  return query
    select su.id, p.display_name, o.id, o.title, c.name, o.starts_at, o.ends_at, v.timezone
    from public.sessions s
    join public.signups   su on su.session_id = s.id and su.status = 'confirmed'
    join public.profiles  p  on p.id = su.player_id
    join public.signups   ot on ot.player_id = su.player_id and ot.status = 'confirmed' and ot.session_id <> s.id
    join public.sessions  o  on o.id = ot.session_id and o.status = 'published' and o.ends_at > now()
    join public.campaigns c  on c.id = o.campaign_id
    join public.venues    v  on v.id = o.venue_id
    where s.id = p_session_id
      and p_starts_at < p_ends_at
      and tstzrange(o.starts_at, o.ends_at, '[)') && tstzrange(p_starts_at, p_ends_at, '[)')
      and not (s.status = 'published'
               and tstzrange(o.starts_at, o.ends_at, '[)') && tstzrange(s.starts_at, s.ends_at, '[)'))
    order by o.starts_at, o.id, lower(p.display_name), su.id;
end;
$$;
revoke execute on function public.preview_session_clashes(uuid, timestamptz, timestamptz) from public, anon;
grant  execute on function public.preview_session_clashes(uuid, timestamptz, timestamptz) to authenticated;
revoke execute on function private.game_time(timestamptz, timestamptz, text),
  private.tell_schedule_change(), private.fix_schedule_message() from public, anon, authenticated;

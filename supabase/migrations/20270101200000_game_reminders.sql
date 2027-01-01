-- =============================================================================
-- A Discord reminder to players on the day of their game
-- =============================================================================
-- Owner decisions, 2027-01-01:
--   * only players with a seat, not the waitlist;
--   * at 9 AM on the day of the game; for a game before 11 AM, 2 hours before
--     it starts, even if that's before 9 AM (times are the venue's);
--   * whoever gets a seat after that moment gets no reminder;
--   * "I can't make it" asks "Are you sure?" first, and then gives the seat up
--     as on the site, so it goes to the waitlist;
--   * its own switch on the profile page, on by default;
--   * a game that moves to another day is reminded of again. If the new time's
--     moment has already passed, the message about the move has to do.
--
-- Adds a column, a table and a timer; changes no existing data.
-- Needs 20270101190000. Deploy the new discord-buttons function BEFORE this:
-- the old one refuses the new buttons.
--
-- New: part 2, 3 and 5. Parts 1 and 4 repeat existing functions, with each
-- change marked "New".
-- =============================================================================

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles add column notify_games boolean not null default true;
grant update (notify_games) on public.profiles to authenticated;

-- From 20261231235900.
create or replace function private.drop_unwanted_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages
  set state = 'expired'
  where profile_id = new.id and state = 'pending'
    and ((not new.notify_openings and kind in ('signup_opening', 'signup_reminder', 'signup_dm'))
         or (not new.notify_seats and kind like 'waitlist%')
         or (not new.notify_signups and kind in ('signup_confirmed', 'signup_waiting'))
         or (not new.notify_games and kind = 'game_reminder')  -- New.
         or (not new.notify_reminders and kind in ('dm_reminder', 'dm_roster_change'))
         or (not new.notify_new_users and kind = 'new_user')
         or (not new.notify_problems and kind = 'app_problem')
         or (new.role <> 'admin' and kind in ('new_user', 'app_problem'))
         or (new.role = 'player' and kind in ('signup_dm', 'dm_reminder', 'dm_roster_change')));
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_signups, notify_games, notify_reminders,
    notify_new_users, notify_problems, role
  on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_signups and not new.notify_signups)
        or (old.notify_games and not new.notify_games)  -- New.
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_new_users and not new.notify_new_users)
        or (old.notify_problems and not new.notify_problems)
        or old.role is distinct from new.role)
  execute function private.drop_unwanted_messages();

-- ---- 2. When, and what it says ---------------------------------------------------------
-- The latest reminder for a signup, and the start time it was about.
create table private.game_reminders (
  signup_id  uuid primary key references public.signups (id) on delete cascade,
  starts_at  timestamptz not null,
  message_id uuid references public.discord_messages (id) on delete set null
);
create index game_reminders_message on private.game_reminders (message_id);
alter table private.game_reminders enable row level security;
revoke all on private.game_reminders from public, anon, authenticated;

create function private.game_reminder_time(p_starts_at timestamptz, p_tz text)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select case when (p_starts_at at time zone p_tz)::time >= '11:00'
    then ((p_starts_at at time zone p_tz)::date + time '09:00') at time zone p_tz
    else p_starts_at - interval '2 hours' end;
$$;

create function private.game_reminder_body(su public.signups)
returns text
language sql
stable
set search_path = ''
as $$
  select 'Reminder: you have a seat in ' || private.session_title(s, v.timezone)
    || ' as ' || private.discord_plain(ch.name)
    || ', at ' || private.discord_plain(t.name) || ' in ' || private.discord_plain(v.name) || E'.\n'
    || 'Can''t make it? '
    || replace(private.session_link(s.id, 'Give up your seat'), ' here: ', ' here, so someone else can play: ')
    || E'\nYou can turn these messages off on your profile.'
  from public.sessions s
  join public.venues v on v.id = s.venue_id
  join public.game_tables t on t.id = s.table_id
  join public.characters ch on ch.id = su.character_id
  where s.id = su.session_id;
$$;

-- ---- 3. Sending ---------------------------------------------------------------------------
create function private.send_game_reminders()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_message uuid;
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_game_reminders')) then
    return;
  end if;

  -- Not delivered yet, and no longer true: seat given up, or the game was
  -- cancelled or moved.
  update public.discord_messages m set state = 'expired'
  from private.game_reminders r
  join public.signups su on su.id = r.signup_id
  join public.sessions s on s.id = su.session_id
  where m.id = r.message_id and m.state = 'pending'
    and (su.status <> 'confirmed' or s.status <> 'published' or s.starts_at <> r.starts_at);

  for x in
    select su as signup, s.starts_at
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    cross join lateral private.game_reminder_time(s.starts_at, v.timezone) as due
    join public.signups su on su.session_id = s.id and su.status = 'confirmed'
      and coalesce(su.confirmed_at, su.created_at) <= due
    join public.profiles p on p.id = su.player_id and p.notify_games
    left join private.game_reminders r on r.signup_id = su.id
    where s.status = 'published'
      and s.starts_at > now() and s.starts_at < now() + interval '1 day'
      -- An hour to catch up if the timer stood still. Later than that, a
      -- reminder is for a moment that has passed.
      and now() >= due and now() < due + interval '1 hour'
      and r.starts_at is distinct from s.starts_at
  loop
    v_message := private.queue_discord_message(
      (x.signup).player_id, 'game_reminder', private.game_reminder_body(x.signup), x.starts_at);
    perform private.with_buttons(v_message, (x.signup).id, 'reminder');
    insert into private.game_reminders (signup_id, starts_at, message_id)
    values ((x.signup).id, x.starts_at, v_message)
    on conflict (signup_id) do update
      set starts_at = excluded.starts_at, message_id = excluded.message_id;
  end loop;
end;
$$;

-- ---- 4. The buttons -------------------------------------------------------------------------
alter table private.message_buttons
  drop constraint message_buttons_kind_check,
  add constraint message_buttons_kind_check
    check (kind in ('offer', 'open_seat', 'leave', 'signup', 'reminder'));

-- From 20261231230000.
create or replace function private.button_components(p_message_id uuid, p_kind text)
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
               ('switch',    2, 'keep',   2, 'Keep my other seat'),
               ('reminder',  1, 'cant',     2, 'I can''t make it'),     -- New, and the two below.
               ('sure',      1, 'giveup',   4, 'Yes, give up my seat'),
               ('sure',      2, 'keepseat', 2, 'No, keep my seat')) b(kind, n, action, style, label)
  where b.kind = p_kind;
$$;

-- From 20261231235500.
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
           -- New: as long as they have the seat, at the time the message says.
           when b.kind = 'reminder' then su.status = 'confirmed' and exists (
             select 1 from private.game_reminders r
             where r.message_id = b.message_id and r.starts_at = s.starts_at)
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

-- ---- 5. A tap -------------------------------------------------------------------------------
-- p_action: cant (asks first), giveup (yes) or keepseat (no).
create function public.answer_reminder_message(p_message_id uuid, p_discord_id text, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b        private.message_buttons;
  su       public.signups;
  s        public.sessions;
  v_body   text;
  v_title  text;
  v_claims text := current_setting('request.jwt.claims', true);
  v_code   text;
  v_final  text;
begin
  if p_action is null or p_action not in ('cant', 'giveup', 'keepseat') then
    raise exception 'BAD_ACTION';
  end if;

  -- 1. The message, only if it was sent to this person. The lock makes two
  --    quick taps wait for each other.
  select mb.* into b
  from private.message_buttons mb
  join public.signups g on g.id = mb.signup_id
  join public.profiles p on p.id = g.player_id
  where mb.message_id = p_message_id and mb.kind = 'reminder' and p.discord_id = p_discord_id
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
  select private.session_title(s, v.timezone) into strict v_title from public.venues v where v.id = s.venue_id;

  -- 2. Still true: ask, or go back to the message, or give up the seat as this
  --    player, through the same function as the site.
  if private.buttons_work(b.message_id) then
    if p_action = 'cant' then
      return jsonb_build_object(
        'content', private.body_above_buttons(v_body)
                || E'\n\n**Are you sure?** Your seat goes to the next player who wants it.',
        'components', private.button_components(b.message_id, 'sure'));
    elsif p_action = 'keepseat' then
      return jsonb_build_object(
        'content', private.body_above_buttons(v_body) || private.tap_line(b.message_id),
        'components', private.button_components(b.message_id, 'reminder') || private.below_buttons(v_body));
    end if;
    perform set_config('request.jwt.claims',
      jsonb_build_object('sub', su.player_id, 'role', 'authenticated')::text, true);
    begin
      perform public.cancel_signup(su.id);
      v_final := 'You gave up your seat in ' || v_title || E'.\n'
              || private.session_link(s.id, 'If you change your mind, sign up');
    exception when others then
      v_code := sqlerrm;
    end;
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    if v_final is null and v_code not in ('SESSION_STARTED', 'ALREADY_CANCELLED') then
      -- Nothing was changed, so they can try again.
      raise warning 'answer_reminder_message(%, %): %', p_message_id, p_action, v_code;
      return jsonb_build_object(
        'content', private.body_above_buttons(v_body) || E'\n\n**' || private.tap_refusal(v_code, s) || '**',
        'components', private.button_components(b.message_id, 'reminder'));
    end if;
  end if;

  -- 3. Done, or too late: the message says how it stands, and its buttons go.
  --    The sender writes it once more a little later, in case Discord missed
  --    the answer to the tap.
  v_final := coalesce(v_final, case
    when su.status = 'cancelled' or v_code = 'ALREADY_CANCELLED' then
      'You don''t have a seat in ' || v_title || ' any more.'
    when s.status <> 'published' then v_title || ' was cancelled.'
    when now() >= s.starts_at then v_title || ' has already started.'
    when su.status = 'waitlist' then
      'You''re on the waitlist for ' || v_title || E' now.\n'
      || private.session_link(s.id, 'See your place or leave the waitlist')
    else 'This game has moved. It''s now ' || v_title || E'.\n'
      || private.session_link(s.id, 'See or cancel your signup') end);
  update private.message_buttons
  set final_body = v_final, attempts = attempts + 1, next_attempt_at = now() + interval '10 seconds'
  where message_id = b.message_id;
  return jsonb_build_object('content', v_final, 'components', '[]'::jsonb);
end;
$$;

revoke execute on function
  private.game_reminder_time(timestamptz, text),
  private.game_reminder_body(public.signups),
  private.send_game_reminders(),
  public.answer_reminder_message(uuid, text, text)
from public, anon, authenticated;
grant execute on function public.answer_reminder_message(uuid, text, text) to service_role;

-- ---- 6. The timer ---------------------------------------------------------------------------
-- From 20261230070000: the check that notices a stopped timer knows this one too.
create or replace function private.minute_jobs()
returns table (jobname text, label text, max_gap interval)
language sql
immutable
set search_path = ''
as $$
  values ('send-discord-messages', 'sending Discord messages', interval '5 minutes'),
         ('advance-waitlists',     'moving the waitlists along', interval '5 minutes'),
         ('signup-messages',       'announcing when signup opens', interval '5 minutes'),
         ('channel-posts',         'the channel posts', interval '5 minutes'),
         ('dm-reminders',          'reminding DMs before a session', interval '5 minutes'),
         ('game-reminders',        'reminding players on game day', interval '5 minutes'),  -- New.
         ('check-app',             'checking for problems', interval '15 minutes');
$$;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('game-reminders', '* * * * *', 'select private.send_game_reminders()');
  else
    raise notice 'pg_cron not installed: game reminder timer not scheduled';
  end if;
end
$do$;

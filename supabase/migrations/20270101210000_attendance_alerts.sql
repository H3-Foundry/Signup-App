-- =============================================================================
-- Reminding DMs to mark attendance
-- =============================================================================
-- Owner decisions, 2027-01-01:
--   * the game's DM (or the campaign's DMs, if it has none) gets a message one
--     week after the game and again after two; admins get one after three;
--   * also for a game nobody had a seat in: it may not have happened, or
--     someone came who isn't on the site;
--   * people who came but aren't on the site are recorded as a number, without
--     names. They don't count toward who is a regular;
--   * sent at 9 AM (venue time), with its own switch, on by default;
--   * nothing about games that were already past their first week when this
--     migration is applied.
--
-- Adds two columns, a table, a setting and a timer; changes no existing data.
-- Needs 20270101200000. The site works before and after this.
--
-- New: parts 2, 4 and 5. Parts 1, 3 and 6 repeat existing functions, with each
-- change marked "New".
-- =============================================================================

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles add column notify_attendance boolean not null default true;
grant update (notify_attendance) on public.profiles to authenticated;

-- From 20270101200000.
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
         or (not new.notify_games and kind = 'game_reminder')
         or (not new.notify_reminders and kind in ('dm_reminder', 'dm_roster_change'))
         or (not new.notify_attendance and kind in ('attendance_dm', 'attendance_admin'))  -- New.
         or (not new.notify_new_users and kind = 'new_user')
         or (not new.notify_problems and kind = 'app_problem')
         or (new.role <> 'admin' and kind in ('new_user', 'app_problem', 'attendance_admin'))  -- New: the last one.
         or (new.role = 'player' and kind in ('signup_dm', 'dm_reminder', 'dm_roster_change',
                                              'attendance_dm')));  -- New: the last one.
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_signups, notify_games, notify_reminders,
    notify_attendance, notify_new_users, notify_problems, role
  on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_signups and not new.notify_signups)
        or (old.notify_games and not new.notify_games)
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_attendance and not new.notify_attendance)  -- New.
        or (old.notify_new_users and not new.notify_new_users)
        or (old.notify_problems and not new.notify_problems)
        or old.role is distinct from new.role)
  execute function private.drop_unwanted_messages();

-- ---- 2. Who was told what --------------------------------------------------------------
-- Step 1 and 2: the DM, after one and two weeks. Step 3: the admins, after three.
create table private.attendance_alerts (
  session_id uuid not null references public.sessions (id) on delete cascade,
  step       smallint not null check (step between 1 and 3),
  messages   uuid[] not null default '{}',  -- empty: there was nobody to tell
  created_at timestamptz not null default now(),
  primary key (session_id, step)
);
alter table private.attendance_alerts enable row level security;
revoke all on private.attendance_alerts from public, anon, authenticated;

-- Games whose first week ended before this moment are left alone. Without this
-- row nothing is sent at all.
insert into private.settings (key, value) values ('attendance_alerts_from', now()::text);

-- ---- 3. People who aren't on the site ------------------------------------------------------
alter table public.attendance_sheets
  add column guests smallint not null default 0 check (guests between 0 and 50);

-- From 20261231050000. Dropped first: with one more parameter it would be a
-- second function beside the old one. p_guests null keeps the number as it is,
-- which is what a site without the field sends.
drop function public.save_attendance(uuid, uuid[], uuid[]);
create function public.save_attendance(p_session_id uuid, p_came uuid[], p_absent uuid[],
                                       p_guests int default null)  -- New.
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
  if p_guests not between 0 and 50 then  -- New.
    raise exception 'ATTENDANCE_BAD_GUESTS';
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

  -- Anyone else needs a character in the campaign, or to be marked already.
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
  insert into public.attendance_sheets (campaign_id, session_id, marked_by, guests)
  values (v_session.campaign_id, p_session_id, auth.uid(), coalesce(p_guests, 0))
  on conflict (session_id) do update
    set marked_by = excluded.marked_by, marked_at = now(),
        guests = coalesce(p_guests, attendance_sheets.guests)  -- New.
  returning id into v_sheet;

  delete from public.attendance where sheet_id = v_sheet and player_id <> all (v_all);
  insert into public.attendance (sheet_id, player_id, came)
  select distinct v_sheet, x.player_id, x.player_id = any (v_came)
  from unnest(v_all) x(player_id)
  on conflict (sheet_id, player_id) do update set came = excluded.came
  where attendance.came <> excluded.came;
end;
$$;
revoke execute on function public.save_attendance(uuid, uuid[], uuid[], int) from public, anon;
grant  execute on function public.save_attendance(uuid, uuid[], uuid[], int) to authenticated, service_role;

-- ---- 4. The list on the Manage page -----------------------------------------------------------
-- Games that are over and not marked, of everyone the caller runs games for
-- (admins: all), latest first.
create function public.unmarked_games()
returns table (session_id uuid, title text, campaign_name text, starts_at timestamptz,
               ends_at timestamptz, venue_timezone text, confirmed int, seat_cap int)
language sql stable security definer
set search_path = ''
as $$
  select s.id, s.title, c.name, s.starts_at, s.ends_at, v.timezone,
         (select count(*)::int from public.signups su where su.session_id = s.id and su.status = 'confirmed'),
         s.seat_cap::int
  from public.sessions s
  join public.campaigns c on c.id = s.campaign_id
  join public.venues v on v.id = s.venue_id
  where s.status = 'published' and s.ends_at <= now()
    and not exists (select 1 from public.attendance_sheets sh where sh.session_id = s.id)
    and private.can_manage_session(s.id)
  order by s.starts_at desc, s.id;
$$;
revoke execute on function public.unmarked_games() from public, anon;
grant  execute on function public.unmarked_games() to authenticated, service_role;

-- ---- 5. The messages ------------------------------------------------------------------------------
-- 9 AM at the venue, this many weeks after the day of the game.
create function private.attendance_alert_time(p_starts_at timestamptz, p_tz text, p_step int)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select ((p_starts_at at time zone p_tz)::date + 7 * p_step + time '09:00') at time zone p_tz;
$$;

-- Who can be asked as the DM: the session's own, unless they left the campaign
-- or aren't a DM any more; else the campaign's DMs.
create function private.attendance_dms(s public.sessions)
returns uuid[]
language sql
stable
set search_path = ''
as $$
  with own as (
    select p.id from public.profiles p
    where p.id = s.dm_id and p.role in ('dm', 'admin')
      and not exists (select 1 from private.ended_session_dms e
                      where e.session_id = s.id and e.profile_id = p.id)
  )
  select array(
    select id from own
    union all
    select p.id from public.campaign_staff cs
    join public.profiles p on p.id = cs.profile_id and p.role in ('dm', 'admin')
    where cs.campaign_id = s.campaign_id and not exists (select 1 from own));
$$;

create function private.attendance_alert_body(s public.sessions, p_step int)
returns text
language sql
stable
set search_path = ''
as $$
  select case
      when p_step = 3 then
        'Attendance still isn''t marked for ' || g.title || coalesce(', run by ' || g.dms, '')
        || E'. If you know who came, could you please mark it? Thank you!\n'
        || 'Mark attendance' || g.link
      when not g.seats then
        'Nobody had a seat in ' || g.title || E'. Did it take place?\n'
        || E'If it did, could you please record who came? If not, please mark it as cancelled. Thank you!\n'
        || 'You can do both' || g.link
      else
        'Thanks for running ' || g.title || '! When you have a moment, could you please mark who came?'
        -- Not where the campaign has its own list: attendance isn't used there.
        || case when g.listed then ''
                else ' Until then, this game doesn''t count toward who is a regular.' end
        || E'\nMark attendance' || g.link
    end || E'\nYou can turn these messages off on your profile.'
  from (
    select private.session_title(s, v.timezone) as title,
           exists (select 1 from public.signups su
                   where su.session_id = s.id and su.status = 'confirmed') as seats,
           (select l.in_force from private.regular_by_list(s.id, null) l) as listed,
           (select string_agg(private.discord_plain(p.display_name), ' and ' order by lower(p.display_name), p.id)
            from public.profiles p where p.id = any (private.attendance_dms(s))) as dms,
           coalesce((select ' here: <' || rtrim(value, '/') || '/manage/sessions/' || s.id || '>'
                     from private.settings where key = 'site_url'), ' in the signup app.') as link
    from public.venues v where v.id = s.venue_id) g;
$$;

create function private.send_attendance_alerts()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from     timestamptz := (select value::timestamptz from private.settings where key = 'attendance_alerts_from');
  x          record;
  v_dms      uuid[];
  v_body     text;
  v_messages uuid[];
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_attendance_alerts')) then
    return;
  end if;

  -- Not delivered yet, and no longer needed: marked, or cancelled.
  update public.discord_messages m set state = 'expired'
  from private.attendance_alerts a
  join public.sessions s on s.id = a.session_id
  where m.id = any (a.messages) and m.state = 'pending'
    and (s.status <> 'published'
         or exists (select 1 from public.attendance_sheets sh where sh.session_id = s.id));

  for x in
    select s as game, w.step, d.today
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    cross join lateral (select now() at time zone v.timezone as today) d
    -- The latest step whose time has come. One that was missed altogether is
    -- skipped, so nobody gets two messages at once.
    cross join lateral (
      select max(k) as step from generate_series(1, 3) k
      where private.attendance_alert_time(s.starts_at, v.timezone, k) <= now()) w
    where s.status = 'published' and s.ends_at <= now()
      -- Four weeks after the game there is nothing left to send.
      and s.starts_at > now() - interval '30 days'
      and now() < private.attendance_alert_time(s.starts_at, v.timezone, 4)
      and w.step is not null
      and private.attendance_alert_time(s.starts_at, v.timezone, 1) >= v_from
      and d.today::time >= '09:00' and d.today::time < '22:00'
      and not exists (select 1 from public.attendance_sheets sh where sh.session_id = s.id)
      and not exists (select 1 from private.attendance_alerts a
                      where a.session_id = s.id and a.step >= w.step)
    order by s.starts_at, s.id
  loop
    v_dms  := private.attendance_dms(x.game);
    v_body := private.attendance_alert_body(x.game, x.step);
    select coalesce(array_agg(q.id) filter (where q.id is not null), '{}') into v_messages
    from (
      select private.queue_discord_message(p.id,
               case when x.step = 3 then 'attendance_admin' else 'attendance_dm' end, v_body,
               -- Never at night, also when Discord is slow to answer.
               (x.today::date + time '22:00') at time zone v.timezone) as id
      from public.profiles p
      join public.venues v on v.id = (x.game).venue_id
      where p.notify_attendance
        and case when x.step < 3 then p.id = any (v_dms)
                 -- An admin who ran the game has been asked twice already.
                 else p.role = 'admin' and p.id <> all (v_dms) end) q;
    insert into private.attendance_alerts (session_id, step, messages)
    values ((x.game).id, x.step, v_messages);
  end loop;
end;
$$;

revoke execute on function
  private.attendance_alert_time(timestamptz, text, int),
  private.attendance_dms(public.sessions),
  private.attendance_alert_body(public.sessions, int),
  private.send_attendance_alerts()
from public, anon, authenticated;

-- ---- 6. The timer -----------------------------------------------------------------------------------
-- From 20270101200000: the check that notices a stopped timer knows this one too.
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
         ('game-reminders',        'reminding players on game day', interval '5 minutes'),
         ('attendance-alerts',     'asking DMs to mark attendance', interval '5 minutes'),  -- New.
         ('check-app',             'checking for problems', interval '15 minutes');
$$;

-- From 20261229050000. An ex-DM gets none of the messages for whoever runs a game.
create or replace function private.queue_discord_message(
  p_profile_id uuid,
  p_kind       text,
  p_body       text,
  p_expires_at timestamptz default null
)
returns uuid
language sql
security definer
set search_path = ''
as $$
  insert into public.discord_messages (profile_id, kind, body, expires_at)
  select p.id, p_kind, p_body, p_expires_at
  from public.profiles p
  where p.id = p_profile_id
    and (p.archived_at is null or p_kind = 'test')
    -- Messages for whoever runs the session, naming its players.
    and (p.role in ('dm', 'admin')
         or p_kind not in ('signup_dm', 'dm_reminder', 'dm_roster_change',
                           'attendance_dm', 'attendance_admin'))  -- New: the last two.
  returning id;
$$;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('attendance-alerts', '* * * * *', 'select private.send_attendance_alerts()');
  else
    raise notice 'pg_cron not installed: attendance alert timer not scheduled';
  end if;
end
$do$;

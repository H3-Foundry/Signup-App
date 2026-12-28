-- A Discord message to whoever runs a session, 90 minutes before it starts:
-- where, when, how many have signed up and who (owner request, 2026-12-28).
-- Owner decisions, same day:
--   * it goes to the session's own DM, or the campaign's DMs if it has none,
--     also when nobody has signed up;
--   * a session published (or moved) too late for that gets it at 30 minutes
--     instead, and nothing if it's too late for that as well;
--   * a session moved to another time after the message is announced again;
--   * no quiet hours: a 10 AM game's message goes out at 8:30;
--   * after it, a message for every change in who has a seat, until the start;
--   * its own switch, notify_reminders, on by default.
-- Needs 20261226240000_channel_posts (and 20261226220000_signup_message_changes).

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles
  add column notify_reminders boolean not null default true;
grant update (notify_reminders) on public.profiles to authenticated;

-- Same as in 20261226220000, plus the reminders.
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
         or (not new.notify_reminders and kind in ('dm_reminder', 'dm_roster_change')));
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_reminders on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_reminders and not new.notify_reminders))
  execute function private.drop_unwanted_messages();

-- ---- 2. Who was told what --------------------------------------------------------------
create table private.dm_reminders (
  session_id uuid not null references public.sessions (id) on delete cascade,
  profile_id uuid not null references public.profiles (id) on delete cascade,
  starts_at  timestamptz not null,           -- the start time they were told
  roster     uuid[] not null,                -- the signups with a seat, as last told
  message_id uuid references public.discord_messages (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (session_id, profile_id)
);
create index dm_reminders_profile on private.dm_reminders (profile_id);
create index dm_reminders_message on private.dm_reminders (message_id);
alter table private.dm_reminders enable row level security;
revoke all on private.dm_reminders from public, anon, authenticated;

-- ---- 3. The text -------------------------------------------------------------------------
-- One line per signup, "• Alex, playing Thorin", in signup order. Stops at
-- p_max characters, because Discord refuses messages over 2000.
create function private.roster_lines(p_signups uuid[], p_ending text, p_max int)
returns text
language sql
stable
set search_path = ''
as $$
  with lines as (
    select row_number() over w as n,
           sum(length(l.line)) over w as so_far,
           l.line
    from (select su.confirmed_at, su.id,
                 '• ' || private.discord_plain(p.display_name) || ', playing '
                 || private.discord_plain(ch.name) || p_ending || E'\n' as line
          from public.signups su
          join public.profiles   p  on p.id = su.player_id
          join public.characters ch on ch.id = su.character_id
          where su.id = any (p_signups)) l
    window w as (order by l.confirmed_at, l.id)
  )
  select coalesce(string_agg(line, '' order by n) filter (where so_far <= p_max), '')
      || case when count(*) filter (where so_far > p_max) > 0
              then '• and ' || count(*) filter (where so_far > p_max) || ' more' || p_ending || E'\n' else '' end
  from lines;
$$;

create function private.seats_taken_line(p_taken int, p_cap int)
returns text
language sql
immutable
set search_path = ''
as $$
  select p_taken || ' of ' || p_cap || case when p_cap = 1 then ' seat is' else ' seats are' end || ' taken';
$$;

-- ---- 4. Sending ----------------------------------------------------------------------------
create function private.send_dm_reminders()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x         record;
  v_minutes int;
  v_waiting int;
  v_out     uuid[];
  v_in      uuid[];
  v_body    text;
  v_id      uuid;
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_dm_reminders')) then
    return;
  end if;

  -- Not delivered yet, and no longer true: cancelled, or moved to another time.
  update public.discord_messages m set state = 'expired'
  from private.dm_reminders d
  join public.sessions s on s.id = d.session_id
  where m.id = d.message_id and m.state = 'pending'
    and (s.status <> 'published' or s.starts_at <> d.starts_at);

  for x in
    select s.id, s.title, s.starts_at, s.seat_cap, v.timezone as tz,
           v.name as venue, t.name as table_name, pr.id as dm,
           d.starts_at as told_start, d.roster as told_roster,
           array(select su.id from public.signups su
                 where su.session_id = s.id and su.status = 'confirmed') as roster
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    join public.game_tables t on t.id = s.table_id
    join public.profiles pr on pr.notify_reminders
      and (pr.id = s.dm_id
           or (s.dm_id is null and exists (
                 select 1 from public.campaign_staff st
                 where st.campaign_id = s.campaign_id and st.profile_id = pr.id)))
    left join private.dm_reminders d on d.session_id = s.id and d.profile_id = pr.id
    where s.status = 'published'
      and s.starts_at > now() and s.starts_at <= now() + interval '90 minutes'
  loop
    if x.told_start is distinct from x.starts_at then
      -- Not told about this start time. The timer runs every minute, so two
      -- minutes is enough to never miss the moment. Whoever comes later than
      -- that waits for the 30-minute one.
      v_minutes := case
        when x.starts_at > now() + interval '88 minutes' then 90
        when x.starts_at > now() + interval '28 minutes'
         and x.starts_at <= now() + interval '30 minutes' then 30
      end;
      continue when v_minutes is null;

      select count(*) into v_waiting from public.signups
      where session_id = x.id and status = 'waitlist';

      v_body := 'Your session "' || private.discord_plain(x.title) || '" starts in roughly '
        || v_minutes || ' minutes, at '
        || to_char(x.starts_at at time zone x.tz, 'FMHH12:MI AM')
        || ' at ' || private.discord_plain(x.table_name)
        || ' in ' || private.discord_plain(x.venue) || E'.\n\n'
        || case when cardinality(x.roster) = 0 then E'Nobody has signed up yet.\n'
           else '**' || private.seats_taken_line(cardinality(x.roster), x.seat_cap) || E':**\n'
                || private.roster_lines(x.roster, '', 1000) end
        || case when v_waiting = 0 then ''
           else E'\n**Waitlist:** ' || v_waiting
                || case when v_waiting = 1 then ' player' else ' players' end || E'\n' end
        || E'\n' || private.session_link(x.id, 'See the current list')
        || E'\nYou can turn these messages off on your profile.';
      v_id := private.queue_discord_message(x.dm, 'dm_reminder', v_body, x.starts_at);

      insert into private.dm_reminders (session_id, profile_id, starts_at, roster, message_id)
      values (x.id, x.dm, x.starts_at, x.roster, v_id)
      on conflict (session_id, profile_id) do update
        set starts_at = excluded.starts_at, roster = excluded.roster,
            message_id = excluded.message_id, created_at = now();
    else
      -- Told already: only what changed since. Someone who gave up a seat and
      -- took it back with the same character within the minute is no change.
      v_out := array(select o.id from public.signups o
                     where o.id = any (x.told_roster) and o.id <> all (x.roster)
                       and not exists (select 1 from public.signups n
                                       where n.id = any (x.roster) and n.player_id = o.player_id
                                         and n.character_id = o.character_id));
      v_in  := array(select n.id from public.signups n
                     where n.id = any (x.roster) and n.id <> all (x.told_roster)
                       and not exists (select 1 from public.signups o
                                       where o.id = any (x.told_roster) and o.player_id = n.player_id
                                         and o.character_id = n.character_id));
      if cardinality(v_out) + cardinality(v_in) > 0 then
        v_body := 'Change for your session "' || private.discord_plain(x.title) || '" at '
          || to_char(x.starts_at at time zone x.tz, 'FMHH12:MI AM') || E':\n'
          || private.roster_lines(v_out, ', no longer has a seat', 500)
          || private.roster_lines(v_in, ', has a seat now', 500)
          || private.seats_taken_line(cardinality(x.roster), x.seat_cap) || E' now.\n'
          || private.session_link(x.id, 'See the current list');
        perform private.queue_discord_message(x.dm, 'dm_roster_change', v_body, x.starts_at);
      end if;
      update private.dm_reminders set roster = x.roster
      where session_id = x.id and profile_id = x.dm and roster is distinct from x.roster;
    end if;
  end loop;
end;
$$;

revoke execute on function
  private.roster_lines(uuid[], text, int),
  private.seats_taken_line(int, int),
  private.send_dm_reminders()
  from public, anon, authenticated;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('dm-reminders', '* * * * *', 'select private.send_dm_reminders()');
  else
    raise notice 'pg_cron not installed: DM reminder timer not scheduled';
  end if;
end
$do$;

-- =============================================================================
-- Discord messages to regulars, and two switches to turn messages off
-- (phase 2, priority windows, step 6)
-- =============================================================================
-- Owner decisions, 2026-12-25 and 2026-12-26:
--   * When signup opens for regulars, each regular gets a message. Published
--     after that time: they get it right away.
--   * When signup opens to everyone, regulars who haven't signed up get a
--     reminder, also when the table is full (it then offers the waitlist).
--     Not if they're on the waitlist, or have a seat elsewhere at that time.
--   * Nothing is sent between 10 PM and 9 AM (the waitlist's quiet hours).
--   * If nobody qualifies as a regular, there is nobody to message here.
--   * Players can turn off (a) these messages, (b) messages about their own
--     seats and waitlist offers. Both start on.
--
-- A session where regulars get no head start (both times equal, or no times)
-- sends nothing.
--
-- After applying: published sessions that are inside their regulars-only
-- window at that moment send their opening message. Sessions already open to
-- everyone send nothing.
--
-- Needs 20261226190000_early_signup.
-- =============================================================================

-- ---- 1. The switches --------------------------------------------------------------
alter table public.profiles
  add column notify_openings boolean not null default true,
  add column notify_seats    boolean not null default true;
grant update (notify_openings, notify_seats) on public.profiles to authenticated;

-- (b): every waitlist message goes through this function. Same as before,
-- except that it queues nothing for someone who turned these off.
create or replace function private.queue_waitlist_message(
  p_profile_id uuid,
  p_kind       text,
  p_body       text,
  p_expires_at timestamptz,
  p_timezone   text,
  p_send_by    timestamptz default null
)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not (select notify_seats from public.profiles where id = p_profile_id) then
    return null;
  end if;
  v_id := private.queue_discord_message(p_profile_id, p_kind, p_body, p_expires_at);
  update public.discord_messages
  set next_attempt_at = private.waitlist_send_time(now(), coalesce(p_send_by, p_expires_at), p_timezone)
  where id = v_id
    and not (select waitlist_overnight from public.profiles where id = p_profile_id);
  return v_id;
end;
$$;

-- Turning a switch off also drops what is still waiting to go out.
create function private.drop_unwanted_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages
  set state = 'expired'
  where profile_id = new.id and state = 'pending'
    and ((not new.notify_openings and kind in ('signup_opening', 'signup_reminder'))
         or (not new.notify_seats and kind like 'waitlist%'));
  return null;
end;
$$;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings) or (old.notify_seats and not new.notify_seats))
  execute function private.drop_unwanted_messages();

-- ---- 2. Who was told what ------------------------------------------------------------
-- By game date: a session moved to another date opens again, so it is
-- announced again.
create table private.signup_notices (
  session_id uuid not null references public.sessions (id) on delete cascade,
  profile_id uuid not null references public.profiles (id) on delete cascade,
  game_date  date not null,
  kind       text not null check (kind in ('signup_opening', 'signup_reminder')),
  message_id uuid references public.discord_messages (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (session_id, game_date, profile_id, kind)
);
create index signup_notices_profile on private.signup_notices (profile_id);
create index signup_notices_message on private.signup_notices (message_id);

-- How far a session's announcements are.
create table private.signup_notice_rounds (
  session_id uuid not null references public.sessions (id) on delete cascade,
  game_date  date not null,
  done       boolean not null default false,  -- true once it was open to everyone
  primary key (session_id, game_date)
);
alter table private.signup_notices       enable row level security;
alter table private.signup_notice_rounds enable row level security;
revoke all on private.signup_notices, private.signup_notice_rounds from public, anon, authenticated;

-- Already open to everyone before this existed: nothing to announce.
insert into private.signup_notice_rounds (session_id, game_date, done)
select s.id, (s.starts_at at time zone v.timezone)::date, true
from public.sessions s join public.venues v on v.id = s.venue_id
where s.status = 'published' and s.starts_at > now()
  and (s.general_open_at is null or s.general_open_at <= now());

-- ---- 3. Sending -------------------------------------------------------------------------
create function private.send_signup_messages()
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
      v_title := '"' || s.title || '" ('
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
          || case when v_open then ''
             else 'You''re a regular, so you can sign up before everyone else, who can from '
                  || to_char(s.general_open_at at time zone x.tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
                  || E'.\n' end
          || case when v_free > 0 then E'No seat is held for you, so sign up to get one.\n'
             else E'The table is already full, but you can join the waitlist.\n' end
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
        where id = v_id;
        insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
        values (s.id, p.id, x.game_date, v_kind, v_id);
      end loop;
    end;
  end loop;
end;
$$;

revoke execute on function
  private.queue_waitlist_message(uuid, text, text, timestamptz, text, timestamptz),
  private.drop_unwanted_messages(),
  private.send_signup_messages()
  from public, anon, authenticated;

-- Skipped on the plain Postgres of the local tests.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('signup-messages', '* * * * *', 'select private.send_signup_messages()');
  else
    raise notice 'pg_cron not installed: signup message timer not scheduled';
  end if;
end
$do$;

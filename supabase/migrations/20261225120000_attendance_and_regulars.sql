-- =============================================================================
-- Attendance and the regulars rule (phase 2, priority windows, step 1)
-- =============================================================================
-- What this adds:
--   1. attendance_sheets + attendance: who came to a session, entered by its DM.
--      A signup never counts as attending.
--   2. sessions.regular_n / regular_m: a session can override the campaign's
--      "N of the last M" numbers. DMs may now set both, on both tables.
--   3. attendance_list() and save_attendance(): what the attendance page
--      (next step) will read and call.
--   4. private.regular_status(): is this player a regular for this session?
--
-- What it does NOT change: nothing calls regular_status() yet, so who can sign
-- up, and when, is exactly as before. Early signup is a later migration.
--
-- Error codes added: SESSION_NOT_PUBLISHED, SESSION_NOT_STARTED,
-- ATTENDANCE_INCOMPLETE, ATTENDANCE_CONFLICT, ATTENDANCE_NOT_IN_CAMPAIGN.
-- =============================================================================

-- ---- 1. Attendance ------------------------------------------------------------
-- One sheet per session whose attendance has been entered. No sheet = not
-- marked, and the session is left out of the regulars rule.
-- A sheet without a session is history from before the app: it has only a
-- campaign and a date, so it never shows on the public board.
alter table public.sessions add constraint sessions_id_campaign_uq unique (id, campaign_id);

create table public.attendance_sheets (
  id          uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.campaigns (id),
  session_id  uuid unique,
  played_on   date,                       -- history only; otherwise the session has the date
  marked_by   uuid references public.profiles (id) on delete set null,  -- last person to save it
  marked_at   timestamptz not null default now(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  -- the sheet's campaign is always the session's campaign
  foreign key (session_id, campaign_id) references public.sessions (id, campaign_id),
  constraint attendance_sheets_session_or_date check ((session_id is null) = (played_on is not null))
);
create index on public.attendance_sheets (campaign_id);
create unique index attendance_sheets_one_history_per_day
  on public.attendance_sheets (campaign_id, played_on) where (session_id is null);

create table public.attendance (
  id         uuid primary key default gen_random_uuid(),
  sheet_id   uuid not null references public.attendance_sheets (id) on delete cascade,
  player_id  uuid not null references public.profiles (id) on delete cascade,
  came       boolean not null,            -- the DM decides whether leaving early counts
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (sheet_id, player_id)
);
create index on public.attendance (player_id);

create trigger set_updated_at before update on public.attendance_sheets for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.attendance        for each row execute function private.set_updated_at();

alter table public.attendance_sheets enable row level security;
alter table public.attendance        enable row level security;
revoke all on public.attendance_sheets, public.attendance from public, anon, authenticated;
-- Read only: all changes go through save_attendance().
grant select on public.attendance_sheets, public.attendance to authenticated;
grant select, insert, update, delete on public.attendance_sheets, public.attendance to service_role;

create policy "attendance_sheets: managers read" on public.attendance_sheets for select to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id)
         or (session_id is not null and private.can_manage_session(session_id)));
-- The inner select follows the policy above, so managers see the rows of the
-- sheets they can see.
create policy "attendance: own or managers read" on public.attendance for select to authenticated
  using (player_id = (select auth.uid())
         or exists (select 1 from public.attendance_sheets sh where sh.id = sheet_id));

-- ---- 2. N and M: per campaign or per session ------------------------------------
-- campaigns.regular_n / regular_m have existed since phase 1. Both numbers are
-- set together or not at all, so 5 (session) of 4 (campaign) can't happen.
alter table public.campaigns
  add constraint campaigns_regular_pair check ((regular_n is null) = (regular_m is null));

alter table public.sessions
  add column regular_n smallint check (regular_n > 0),
  add column regular_m smallint check (regular_m > 0),
  add constraint sessions_regular_pair check ((regular_n is null) = (regular_m is null)),
  add constraint sessions_regular_order check (regular_n <= regular_m);

-- RLS already limits these to the campaign's DMs, the session's own (fill-in)
-- DM for that session, and admins.
grant update (regular_n, regular_m) on public.campaigns to authenticated;
grant update (regular_n, regular_m) on public.sessions  to authenticated;

-- ---- 3. Entering attendance -------------------------------------------------------
-- Everyone the DM can mark: players with a seat, players already marked, and
-- anyone with a character in the campaign (they may have come without signing
-- up). came is null until the DM has marked that player.
create function public.attendance_list(p_session_id uuid)
returns table (player_id uuid, display_name text, character_names text, had_seat boolean, came boolean)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if not private.can_manage_session(p_session_id) then
    raise exception 'NOT_ALLOWED';
  end if;

  return query
  select p.id, p.display_name, ch.names, su.character_id is not null, a.came
  from public.sessions s
  cross join public.profiles p
  left join public.signups su
    on su.session_id = s.id and su.player_id = p.id and su.status = 'confirmed'
  left join public.attendance_sheets sh on sh.session_id = s.id
  left join public.attendance a on a.sheet_id = sh.id and a.player_id = p.id
  -- the character they signed up with, else all of theirs in this campaign
  left join lateral (
    select string_agg(c.name, ', ' order by c.name) as names
    from public.characters c
    where c.owner_id = p.id and c.campaign_id = s.campaign_id
      and (su.character_id is null or c.id = su.character_id)
  ) ch on true
  where s.id = p_session_id
    and (su.character_id is not null or a.id is not null or ch.names is not null)
  order by su.character_id is null, lower(p.display_name), p.id;
end;
$$;

-- Saves the whole sheet; saving again replaces it. Everyone who had a seat must
-- be in one of the two lists, so nobody is counted as absent by oversight.
create function public.save_attendance(p_session_id uuid, p_came uuid[], p_absent uuid[])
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

  -- Anyone else needs a character in the campaign.
  if exists (
    select 1 from unnest(v_all) x(player_id)
    where not exists (select 1 from public.characters c
                      where c.owner_id = x.player_id and c.campaign_id = v_session.campaign_id)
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

revoke execute on function public.attendance_list(uuid)                 from public, anon;
revoke execute on function public.save_attendance(uuid, uuid[], uuid[]) from public, anon;
grant  execute on function public.attendance_list(uuid)                 to authenticated, service_role;
grant  execute on function public.save_attendance(uuid, uuid[], uuid[]) to authenticated, service_role;

-- ---- 4. The regulars rule -----------------------------------------------------------
-- For one player and one session:
--   rule_n, rule_m    the numbers that apply: session's, else campaign's, else 3 of 4
--   days_counted      how many game days were looked at (at most rule_m)
--   days_attended     how many of those the player came to
--   is_regular        days_attended >= rule_n
--   nobody_qualifies  no player is a regular, because the campaign has too little
--                     history or because nobody came often enough. Signup then
--                     opens to everyone at the priority time (owner decision).
--
-- Which game days count: the campaign's latest rule_m days BEFORE this session's
-- date (venue time) that have a marked session someone came to. It works in days
-- because nobody can attend two tables of one campaign on the same day.
-- Left out: cancelled and unmarked sessions, and a day where another table with
-- signups is still unmarked, since its players would wrongly look absent.
create function private.regular_status(p_session_id uuid, p_player_id uuid)
returns table (rule_n int, rule_m int, days_counted int, days_attended int,
               is_regular boolean, nobody_qualifies boolean)
language sql stable security definer
set search_path = ''
as $$
  with target as (
    select s.campaign_id,
           (s.starts_at at time zone v.timezone)::date as day,
           coalesce(s.regular_n, c.regular_n, 3)::int  as n,   -- system default: 3 ...
           coalesce(s.regular_m, c.regular_m, 4)::int  as m    -- ... of 4
    from public.sessions s
    join public.campaigns c on c.id = s.campaign_id
    join public.venues    v on v.id = s.venue_id
    where s.id = p_session_id
  ),
  -- the campaign's published sessions on earlier days
  played as (
    select s.id, (s.starts_at at time zone v.timezone)::date as day
    from target t
    join public.sessions s on s.campaign_id = t.campaign_id and s.status = 'published'
    join public.venues   v on v.id = s.venue_id
    where (s.starts_at at time zone v.timezone)::date < t.day
  ),
  sheets as (
    select sh.id, p.day
    from played p join public.attendance_sheets sh on sh.session_id = p.id
    union all
    select sh.id, sh.played_on
    from target t join public.attendance_sheets sh on sh.campaign_id = t.campaign_id
    where sh.session_id is null and sh.played_on < t.day
  ),
  incomplete as (
    select p.day from played p
    where not exists (select 1 from public.attendance_sheets sh where sh.session_id = p.id)
      and exists (select 1 from public.signups su where su.session_id = p.id and su.status = 'confirmed')
  ),
  days as (
    select sh.day from sheets sh
    where exists (select 1 from public.attendance a where a.sheet_id = sh.id and a.came)
      and not exists (select 1 from incomplete i where i.day = sh.day)
    group by sh.day
    order by sh.day desc
    limit (select m from target)
  ),
  tally as (
    select a.player_id, count(distinct sh.day)::int as attended
    from days d
    join sheets sh on sh.day = d.day
    join public.attendance a on a.sheet_id = sh.id and a.came
    group by a.player_id
  )
  select t.n, t.m,
         (select count(*)::int from days),
         coalesce(me.attended, 0),
         coalesce(me.attended, 0) >= t.n,
         not exists (select 1 from tally x where x.attended >= t.n)
  from target t
  left join tally me on me.player_id = p_player_id;
$$;

-- Internal: it answers about any player, so app users can't call it. Early
-- signup will call it from the seat functions.
revoke execute on function private.regular_status(uuid, uuid) from public, anon, authenticated;

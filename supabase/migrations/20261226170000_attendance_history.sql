-- =============================================================================
-- Attendance from before the app (phase 2, priority windows, step 3)
-- =============================================================================
-- What this adds:
--   1. history_players: one row per person in the old records, with the name
--      used there and, if known, their Discord username.
--   2. attendance_history: which past game days each of them came to. The game
--      days themselves are attendance_sheets without a session (step 1), so
--      they never show on the board or campaign pages.
--   3. Linking a person to an account: by itself at first login when the
--      Discord username matches exactly, or by an admin.
--   4. private.regular_status() now counts this history.
--
-- Only admins can read the names. The records themselves are NOT here: this
-- repo is public. They are loaded separately, straight into the database.
--
-- What it does NOT change: nothing calls regular_status() yet, so who can sign
-- up, and when, is exactly as before.
--
-- Error codes added: PLAYER_NOT_FOUND, HISTORY_PLAYER_NOT_FOUND.
-- =============================================================================

-- ---- 1 and 2. The records -------------------------------------------------------
create table public.history_players (
  id               uuid primary key default gen_random_uuid(),
  source_name      text not null check (btrim(source_name) <> ''),
  discord_username text check (discord_username = lower(btrim(discord_username)) and discord_username <> ''),
  profile_id       uuid references public.profiles (id) on delete set null,  -- null = no account linked yet
  linked_by        uuid references public.profiles (id) on delete set null,  -- the admin; null = matched by username
  linked_at        timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index history_players_source_name_uq on public.history_players (lower(btrim(source_name)));
create unique index history_players_username_uq    on public.history_players (discord_username);
create index on public.history_players (profile_id);

-- A row means they came: the old records list only people who did.
create table public.attendance_history (
  sheet_id          uuid not null references public.attendance_sheets (id) on delete cascade,
  history_player_id uuid not null references public.history_players (id) on delete cascade,
  primary key (sheet_id, history_player_id)
);
create index on public.attendance_history (history_player_id);

create trigger set_updated_at before update on public.history_players for each row execute function private.set_updated_at();

alter table public.history_players    enable row level security;
alter table public.attendance_history enable row level security;
revoke all on public.history_players, public.attendance_history from public, anon, authenticated;
grant select on public.history_players, public.attendance_history to authenticated;
grant select, insert, update, delete on public.history_players, public.attendance_history to service_role;

create policy "history_players: admin read" on public.history_players for select to authenticated
  using ((select private.is_admin()));
create policy "attendance_history: admin read" on public.attendance_history for select to authenticated
  using ((select private.is_admin()));

-- ---- 3. Linking to accounts ------------------------------------------------------
-- Exact Discord username only; a name is never guessed. Links the given account,
-- or with null every account that matches. Returns how many were linked.
create function private.match_history_players(p_profile_id uuid)
returns integer
language plpgsql security definer
set search_path = ''
as $$
declare
  n int;
begin
  update public.history_players hp
  set profile_id = p.id, linked_by = null, linked_at = now()
  from public.profiles p
  where hp.profile_id is null
    and hp.discord_username = lower(btrim(p.discord_username))
    and (p_profile_id is null or p.id = p_profile_id);
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke execute on function private.match_history_players(uuid) from public, anon, authenticated;

-- First login. A trigger of its own, so handle_new_user() stays as it is. A
-- problem here must never stop someone from logging in.
create function private.match_history_on_new_profile()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  begin
    perform private.match_history_players(new.id);
  exception when others then
    raise warning 'match_history_players failed for %: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;
revoke execute on function private.match_history_on_new_profile() from public, anon, authenticated;

create trigger match_history after insert on public.profiles
  for each row execute function private.match_history_on_new_profile();

-- Admin: link someone by hand, or move or undo a wrong link (null). Undoing also
-- clears the Discord username, which would otherwise link them again.
create function public.link_history_player(p_history_player_id uuid, p_profile_id uuid)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  if p_profile_id is not null and not exists (select 1 from public.profiles where id = p_profile_id) then
    raise exception 'PLAYER_NOT_FOUND';
  end if;
  update public.history_players
  set profile_id = p_profile_id,
      discord_username = case when p_profile_id is null then null else discord_username end,
      linked_by = case when p_profile_id is null then null else auth.uid() end,
      linked_at = case when p_profile_id is null then null else now() end
  where id = p_history_player_id;
  if not found then
    raise exception 'HISTORY_PLAYER_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function public.link_history_player(uuid, uuid) from public, anon;
grant  execute on function public.link_history_player(uuid, uuid) to authenticated, service_role;

-- ---- 4. The regulars rule counts history -------------------------------------------
-- Same as step 1's (see there for the columns and which days count), except:
--   - who came is read from the app's attendance AND the history above;
--   - a history player with no account yet still counts when asking whether
--     anybody qualifies, if their Discord username is known: they are recognised
--     the moment they first log in. Without a username they don't count for
--     that, because nothing would let them in early.
create or replace function private.regular_status(p_session_id uuid, p_player_id uuid)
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
  -- everyone who came, from the app and from history. person is the account, or
  -- the history player's own id while they have none.
  came as (
    select a.sheet_id, a.player_id as person, true as known
    from sheets sh join public.attendance a on a.sheet_id = sh.id and a.came
    union
    select h.sheet_id, coalesce(hp.profile_id, hp.id),
           hp.profile_id is not null or hp.discord_username is not null
    from sheets sh
    join public.attendance_history h on h.sheet_id = sh.id
    join public.history_players hp on hp.id = h.history_player_id
  ),
  incomplete as (
    select p.day from played p
    where not exists (select 1 from public.attendance_sheets sh where sh.session_id = p.id)
      and exists (select 1 from public.signups su where su.session_id = p.id and su.status = 'confirmed')
  ),
  days as (
    select sh.day from sheets sh
    where exists (select 1 from came c where c.sheet_id = sh.id)
      and not exists (select 1 from incomplete i where i.day = sh.day)
    group by sh.day
    order by sh.day desc
    limit (select m from target)
  ),
  tally as (
    select c.person, bool_or(c.known) as known, count(distinct sh.day)::int as attended
    from days d
    join sheets sh on sh.day = d.day
    join came c on c.sheet_id = sh.id
    group by c.person
  )
  select t.n, t.m,
         (select count(*)::int from days),
         coalesce(me.attended, 0),
         coalesce(me.attended, 0) >= t.n,
         not exists (select 1 from tally x where x.known and x.attended >= t.n)
  from target t
  left join tally me on me.person = p_player_id;
$$;

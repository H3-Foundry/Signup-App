-- =============================================================================
-- Player bans, and character blocks that free the seat (owner decisions, 2026-12-28)
--
--   * A DM can ban a player from one campaign, or from all campaigns they run.
--     An admin can also ban a player everywhere, or from any one campaign.
--   * A ban stops new signups, waitlist places and switches. Rosters of past
--     sessions don't change. It lasts until someone lifts it.
--   * The player's places in upcoming covered sessions are given up in the same
--     transaction, and freed seats go to the waitlist. The same happens when a
--     character is blocked. Lifting a ban or block gives nothing back.
--   * A DM's bans are private to that DM and the admins. Every DM sees who is
--     on the global list; only admins see its reasons.
--   * The banned player gets a neutral refusal. The code is neutral too
--     (SIGNUP_UNAVAILABLE), because the browser receives it.
--   * A ban remembers the Discord ID, so a new account doesn't escape it.
--   * It only concerns signing up: a banned DM keeps their role.
--
-- Not covered: a session the DM only fills in for, in someone else's campaign.
--
-- Needs 20261228235500_new_user_messages. The next file, _bans_no_openings,
-- belongs with this one.
-- =============================================================================

-- ---- 1. The table ----------------------------------------------------------------
create table public.bans (
  id          uuid primary key default gen_random_uuid(),
  player_id   uuid references public.profiles (id) on delete set null,  -- null = account deleted
  discord_id  text,
  player_name text not null,      -- the name at the time, for when the account is gone
  scope       text not null check (scope in ('campaign', 'all_of_dm', 'global')),
  campaign_id uuid references public.campaigns (id) on delete cascade,
  dm_id       uuid references public.profiles (id) on delete cascade,
  reason      text check (length(reason) <= 500),
  set_by      uuid references public.profiles (id) on delete set null,
  set_at      timestamptz not null default now(),
  lifted_by   uuid references public.profiles (id) on delete set null,
  lifted_at   timestamptz,        -- null = in force; lifted bans stay as history
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check ((scope = 'campaign')  = (campaign_id is not null)),
  check ((scope = 'all_of_dm') = (dm_id is not null))
);
create index bans_player   on public.bans (player_id)  where (lifted_at is null);
create index bans_discord  on public.bans (discord_id) where (lifted_at is null);
create index bans_campaign on public.bans (campaign_id);
create index bans_dm       on public.bans (dm_id);
create index bans_set_by   on public.bans (set_by);
create index bans_lifted_by on public.bans (lifted_by);

create trigger set_updated_at before update on public.bans
  for each row execute function private.set_updated_at();

-- No direct access and no policies: everything goes through the functions below.
alter table public.bans enable row level security;
revoke all on public.bans from public, anon, authenticated;
grant select, insert, update, delete on public.bans to service_role;

-- ---- 2. Who is banned where ----------------------------------------------------------
-- "All campaigns a DM runs" is looked up each time, so it follows the DM when
-- they start or leave a campaign, and rests while they don't have the DM role.
create function private.ban_covers(p_scope text, p_ban_campaign uuid, p_dm uuid, p_campaign uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select case p_scope
    when 'global'    then true
    when 'campaign'  then p_ban_campaign = p_campaign
    when 'all_of_dm' then exists (
      select 1 from public.campaign_staff st
      join public.profiles p on p.id = st.profile_id
      where st.campaign_id = p_campaign and st.profile_id = p_dm and p.role in ('dm', 'admin'))
  end;
$$;

create function private.is_banned(p_player_id uuid, p_campaign_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    join public.bans b on b.player_id = p.id or b.discord_id = p.discord_id
    where p.id = p_player_id
      and b.lifted_at is null
      and private.ban_covers(b.scope, b.campaign_id, b.dm_id, p_campaign_id));
$$;

-- ---- 3. The check every signup goes through ----------------------------------------------
-- Changed: only step 2b.
create or replace function private.lock_and_check_signup(
  p_uid          uuid,
  p_session_id   uuid,
  p_character_id uuid
)
returns public.sessions
language plpgsql
set search_path = ''
as $$
declare
  v_session public.sessions;
begin
  if p_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  -- 1. Lock the player, then the session.
  perform 1 from public.profiles where id = p_uid for no key update;
  if not found then
    raise exception 'NOT_LOGGED_IN' using detail = 'no profile row';
  end if;

  select * into v_session from public.sessions where id = p_session_id for update;
  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  -- 2. Session is open for signups.
  if v_session.status <> 'published' then
    raise exception 'SESSION_NOT_OPEN';
  end if;
  if now() >= v_session.starts_at then
    raise exception 'SESSION_STARTED';
  end if;
  -- 2b. Not banned. ban_player() takes the same player lock, so a signup can't
  --     slip in while a ban is being set.
  if private.is_banned(p_uid, v_session.campaign_id) then
    raise exception 'SIGNUP_UNAVAILABLE';
  end if;
  -- Regulars from priority_open_at, everyone else from general_open_at.
  if not private.can_sign_up_now(v_session, p_uid) then
    raise exception 'SIGNUPS_NOT_OPEN_YET'
      using detail = private.signup_opens_at(v_session, p_uid)::text;
  end if;

  -- 3. Character belongs to the caller, is active and not blocked.
  perform 1 from public.characters
  where id = p_character_id and owner_id = p_uid and active;
  if not found then
    raise exception 'CHARACTER_INVALID';
  end if;
  perform 1 from public.characters where id = p_character_id and dm_blocked;
  if found then
    raise exception 'CHARACTER_BLOCKED';
  end if;

  -- 3b. The character plays in this session's campaign, and the campaign's
  --     status allows signups.
  perform 1 from public.characters
  where id = p_character_id and campaign_id = v_session.campaign_id;
  if not found then
    raise exception 'CHARACTER_WRONG_CAMPAIGN';
  end if;
  perform 1
  from public.campaigns c
  join public.campaign_statuses cs on cs.id = c.status_id
  where c.id = v_session.campaign_id and cs.allows_signups;
  if not found then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;

  return v_session;
end;
$$;

-- advance_waitlist() asks this before it offers, gives or announces a seat.
-- Someone can still be waiting under a ban: a DM with a ban on "all my
-- campaigns" joins a campaign where that player already waits.
-- Changed: only the first check.
create or replace function private.can_sign_up_now(s public.sessions, p_player_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if private.is_banned(p_player_id, s.campaign_id) then
    return false;
  end if;
  if s.general_open_at is null or now() >= s.general_open_at then
    return true;
  end if;
  if s.priority_open_at is null or now() < s.priority_open_at then
    return false;
  end if;
  return now() >= private.signup_opens_at(s, p_player_id);
end;
$$;

-- ---- 4. Giving up the places ------------------------------------------------------------------
-- The live places a ban would take: upcoming sessions only.
create function private.places_under_ban(p_player_id uuid, p_scope text, p_campaign_id uuid, p_dm_id uuid)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select su.id
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.player_id = p_player_id and su.status <> 'cancelled'
    and s.status <> 'cancelled' and s.starts_at > now()
    and private.ban_covers(p_scope, p_campaign_id, p_dm_id, s.campaign_id);
$$;

create function private.places_of_character(p_character_id uuid)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select su.id
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.character_id = p_character_id and su.status <> 'cancelled'
    and s.status <> 'cancelled' and s.starts_at > now();
$$;

-- The caller holds the player's lock; sessions are locked here in id order,
-- as in switch_seat(). Tells the player once, listing the games. Like
-- "seat_moved", the message is sent even with seat messages turned off, and
-- waits for the morning unless the player allows messages at night.
create function private.remove_from_games(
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
    where su.id = any (p_signup_ids) and su.status <> 'cancelled' and s.starts_at > now()
    order by s.starts_at, s.id
  loop
    update public.signups
    set status = 'cancelled', cancelled_at = now(), waitlist_rank = null
    where id = r.id;
    perform private.close_waitlist_offer(r.id, 'closed');
    perform private.drop_seated_message(r.id);
    perform private.advance_waitlist(r.session_id);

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

-- ---- 5. Setting and lifting a ban ------------------------------------------------------------------
create function private.check_can_ban(p_player_id uuid, p_scope text, p_campaign_id uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  if p_scope is null or p_scope not in ('campaign', 'all_of_dm', 'global')
     or (p_scope = 'campaign') <> (p_campaign_id is not null) then
    raise exception 'BAN_INVALID';
  end if;
  if not (case p_scope
           when 'global'   then private.is_admin()
           when 'campaign' then private.is_admin() or private.is_campaign_staff(p_campaign_id)
           else private.is_dm_or_admin()
         end) then
    raise exception 'NOT_ALLOWED';
  end if;
  if p_player_id = auth.uid() then
    raise exception 'CANNOT_BAN_SELF';
  end if;
end;
$$;

-- Error codes: NOT_LOGGED_IN, NOT_ALLOWED, BAN_INVALID, CANNOT_BAN_SELF,
--   PLAYER_NOT_FOUND, ALREADY_BANNED, REASON_TOO_LONG
-- Returns how many places in upcoming sessions were given up.
create function public.ban_player(
  p_player_id   uuid,
  p_scope       text,
  p_campaign_id uuid default null,
  p_reason      text default null
)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := auth.uid();
  v_dm     uuid := case when p_scope = 'all_of_dm' then auth.uid() end;
  v_reason text := nullif(btrim(p_reason), '');
  v_player public.profiles;
begin
  perform private.check_can_ban(p_player_id, p_scope, p_campaign_id);
  if length(v_reason) > 500 then
    raise exception 'REASON_TOO_LONG';
  end if;

  select * into v_player from public.profiles where id = p_player_id for no key update;
  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;
  -- Only the caller's own bans count here. Another DM's ban on the same
  -- campaign is private, so it isn't given away.
  if exists (select 1 from public.bans b
             where b.lifted_at is null
               and (b.player_id = v_player.id or b.discord_id = v_player.discord_id)
               and b.scope = p_scope
               and b.campaign_id is not distinct from p_campaign_id
               and b.dm_id is not distinct from v_dm
               and (b.scope = 'global' or b.set_by = v_uid)) then
    raise exception 'ALREADY_BANNED';
  end if;

  insert into public.bans (player_id, discord_id, player_name, scope, campaign_id, dm_id, reason, set_by)
  values (v_player.id, v_player.discord_id, v_player.display_name, p_scope, p_campaign_id, v_dm, v_reason, v_uid);

  -- "Signup is open" messages that are still waiting for the morning.
  update public.discord_messages m set state = 'expired'
  from private.signup_notices n
  join public.sessions s on s.id = n.session_id
  where n.profile_id = v_player.id and n.kind in ('signup_opening', 'signup_reminder')
    and m.id = n.message_id and m.state = 'pending'
    and private.ban_covers(p_scope, p_campaign_id, v_dm, s.campaign_id);

  return private.remove_from_games(v_player.id,
    array(select private.places_under_ban(v_player.id, p_scope, p_campaign_id, v_dm)),
    'You no longer have a place in:',
    'If you have questions, please contact an admin.');
end;
$$;

-- An admin lifts any ban, a DM the ones they set.
-- Error codes: BAN_NOT_FOUND (also when it isn't theirs)
create function public.lift_ban(p_ban_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.bans
  set lifted_at = now(), lifted_by = auth.uid()
  where id = p_ban_id and lifted_at is null
    and (private.is_admin()
         or (set_by = auth.uid() and scope <> 'global' and private.is_dm_or_admin()));
  if not found then
    raise exception 'BAN_NOT_FOUND';
  end if;
end;
$$;

-- ---- 6. What the pages read ------------------------------------------------------------------------------
-- Bans in force. Admins: all of them. DMs: their own, and the global list with
-- the player's name only. Players: nothing.
create function public.list_bans()
returns table (id uuid, player_id uuid, player_name text, scope text, campaign_id uuid,
               campaign_name text, dm_name text, reason text, set_by_name text,
               set_at timestamptz, can_lift boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select b.id, b.player_id, coalesce(p.display_name, b.player_name), b.scope, b.campaign_id,
         c.name, dm.display_name,
         case when x.full_view then b.reason end,
         case when x.full_view then sb.display_name end,
         case when x.full_view then b.set_at end,
         x.full_view
  from public.bans b
  cross join lateral (
    select private.is_admin() or (b.scope <> 'global' and b.set_by = auth.uid()) as full_view
  ) x
  left join public.profiles  p  on p.id = b.player_id
  left join public.campaigns c  on c.id = b.campaign_id
  left join public.profiles  dm on dm.id = b.dm_id
  left join public.profiles  sb on sb.id = b.set_by
  where b.lifted_at is null
    and private.is_dm_or_admin()
    and (x.full_view or b.scope = 'global')
  order by lower(coalesce(p.display_name, b.player_name)), b.set_at;
$$;

-- Who a DM can pick: people with a character or a signup in a campaign they
-- run. Admins: everyone. Display names aren't unique, so the characters are
-- there to tell people apart.
create function public.list_bannable_players()
returns table (id uuid, display_name text, characters text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name,
         (select string_agg(ch.name, ', ' order by ch.name) from public.characters ch
          where ch.owner_id = p.id
            and (private.is_admin() or private.is_campaign_staff(ch.campaign_id)))
  from public.profiles p
  where p.id <> auth.uid()
    and (private.is_admin()
         or exists (select 1 from public.characters ch
                    where ch.owner_id = p.id and private.is_campaign_staff(ch.campaign_id))
         or exists (select 1 from public.signups su join public.sessions s on s.id = su.session_id
                    where su.player_id = p.id and private.is_campaign_staff(s.campaign_id)))
  order by lower(p.display_name), p.id;
$$;

-- The places that would be given up, to show before the DM or admin confirms.
create function public.preview_ban(p_player_id uuid, p_scope text, p_campaign_id uuid default null)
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
    order by s.starts_at, s.id;
end;
$$;

create function public.preview_character_block(p_character_id uuid)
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
    order by s.starts_at, s.id;
end;
$$;

-- ---- 7. Blocking a character ---------------------------------------------------------------------------------
-- Changed: takes the player's lock first, and a block gives up the character's
-- places in upcoming sessions. Who may do it is the same as before.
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

-- ---- 8. Permissions ----------------------------------------------------------------------------------------------
revoke execute on function
  private.ban_covers(text, uuid, uuid, uuid),
  private.is_banned(uuid, uuid),
  private.places_under_ban(uuid, text, uuid, uuid),
  private.places_of_character(uuid),
  private.remove_from_games(uuid, uuid[], text, text),
  private.check_can_ban(uuid, text, uuid)
  from public, anon, authenticated;
revoke execute on function
  public.ban_player(uuid, text, uuid, text),
  public.lift_ban(uuid),
  public.list_bans(),
  public.list_bannable_players(),
  public.preview_ban(uuid, text, uuid),
  public.preview_character_block(uuid)
  from public, anon;
grant execute on function
  public.ban_player(uuid, text, uuid, text),
  public.lift_ban(uuid),
  public.list_bans(),
  public.list_bannable_players(),
  public.preview_ban(uuid, text, uuid),
  public.preview_character_block(uuid)
  to authenticated, service_role;

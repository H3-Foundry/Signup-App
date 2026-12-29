-- =============================================================================
-- Archiving people who stopped playing (owner decisions, 2026-12-28)
--
--   * For tidier lists, not to keep anyone out (that's a ban). Admins archive
--     and restore; nothing is deleted, and past rosters, recaps and attendance
--     don't change.
--   * They come back by themselves when they sign up, join a waitlist or add a
--     character, or when an admin gives them the DM or admin role.
--   * Their places in upcoming sessions are given up in the same transaction:
--     freed seats go to the waitlist, or open up. They get one message about it.
--   * After that no Discord messages until they're back, except the test
--     message they ask for themselves on their profile.
--   * Only players can be archived: an admin first changes a DM or admin to
--     player. Refused while they're still the DM of an upcoming session, or
--     the only DM of a campaign that takes signups.
--   * DMs aren't told that someone is archived. The person leaves the
--     attendance list, unless they had a seat or are already marked.
--
-- Also here: messages for a session's DM (signup is open, reminder, roster
-- changes) no longer go to someone who has been set back to player.
--
-- Error codes: NOT_ALLOWED, PLAYER_NOT_FOUND, NOT_A_PLAYER, ALREADY_ARCHIVED,
--   STILL_A_DM, NOT_ARCHIVED
-- Needs 20261229010000_bans (places_under_ban, remove_from_games).
-- =============================================================================

-- ---- 1. The columns ------------------------------------------------------------------
-- Not in any UPDATE grant, so only the functions below change them.
alter table public.profiles
  add column archived_at timestamptz,   -- null = not archived
  add column archived_by uuid references public.profiles (id) on delete set null,
  add constraint profiles_archived_player check (archived_at is null or role = 'player');
create index profiles_archived_by on public.profiles (archived_by);

-- ---- 2. Coming back ---------------------------------------------------------------------
create function private.restore_on_role()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.archived_at := null;
  new.archived_by := null;
  return new;
end;
$$;
create trigger restore_on_role before update of role on public.profiles
  for each row when (new.role <> 'player' and new.archived_at is not null)
  execute function private.restore_on_role();

-- Signing up, joining a waitlist, claiming a seat and switching all end here.
create function private.restore_on_signup()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.profiles set archived_at = null, archived_by = null
  where id = new.player_id and archived_at is not null;
  return null;
end;
$$;
create trigger restore_on_signup after insert or update of status on public.signups
  for each row when (new.status <> 'cancelled')
  execute function private.restore_on_signup();

-- Only when they add it themselves, not when an admin imports one.
create function private.restore_on_character()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() = new.owner_id then
    update public.profiles set archived_at = null, archived_by = null
    where id = new.owner_id and archived_at is not null;
  end if;
  return null;
end;
$$;
create trigger restore_on_character after insert on public.characters
  for each row execute function private.restore_on_character();

-- ---- 3. Archiving and restoring -------------------------------------------------------------
-- What still needs another DM. One row per upcoming session they run, and one
-- without a session for each campaign that would have no DM.
create function private.games_to_hand_over(p_player_id uuid)
returns table (campaign_id uuid, session_id uuid)
language sql
stable
set search_path = ''
as $$
  select s.campaign_id, s.id
  from public.sessions s
  where s.dm_id = p_player_id and s.starts_at > now() and s.status <> 'cancelled'
  union all
  select cs.campaign_id, null
  from public.campaign_staff cs
  join public.campaigns c on c.id = cs.campaign_id
  join public.campaign_statuses st on st.id = c.status_id
  where cs.profile_id = p_player_id and st.allows_signups
    and not exists (
      select 1 from public.campaign_staff o
      join public.profiles p on p.id = o.profile_id
      where o.campaign_id = cs.campaign_id and o.profile_id <> p_player_id
        and p.role in ('dm', 'admin'));
$$;

create function private.check_can_archive(p_player_id uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
declare
  v_player public.profiles;
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  select * into v_player from public.profiles where id = p_player_id;
  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;
  if v_player.role <> 'player' then
    raise exception 'NOT_A_PLAYER';
  end if;
  if v_player.archived_at is not null then
    raise exception 'ALREADY_ARCHIVED';
  end if;
end;
$$;

-- The two lists to show before the admin confirms.
create function public.archive_blockers(p_player_id uuid)
returns table (campaign_id uuid, campaign_name text, session_id uuid, title text,
               starts_at timestamptz, venue_timezone text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_can_archive(p_player_id);
  return query
    select c.id, c.name, s.id, s.title, s.starts_at, v.timezone
    from private.games_to_hand_over(p_player_id) g
    join public.campaigns c on c.id = g.campaign_id
    left join public.sessions s on s.id = g.session_id
    left join public.venues   v on v.id = s.venue_id
    order by lower(c.name), c.id, s.starts_at nulls first, s.id;
end;
$$;

create function public.preview_archive(p_player_id uuid)
returns table (title text, starts_at timestamptz, venue_timezone text, signup_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_can_archive(p_player_id);
  return query
    select s.title, s.starts_at, v.timezone, su.status::text
    from private.places_under_ban(p_player_id, 'global', null, null) x(id)
    join public.signups  su on su.id = x.id
    join public.sessions s  on s.id = su.session_id
    join public.venues   v  on v.id = s.venue_id
    order by s.starts_at, s.id;
end;
$$;

-- Returns how many places in upcoming sessions were given up.
create function public.archive_player(p_player_id uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count int;
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  -- The lock every signup takes, so one can't slip in halfway.
  perform 1 from public.profiles where id = p_player_id for no key update;
  perform private.check_can_archive(p_player_id);
  if exists (select 1 from private.games_to_hand_over(p_player_id)) then
    raise exception 'STILL_A_DM';
  end if;

  -- Messages that haven't gone out yet, then the one about the lost places.
  update public.discord_messages set state = 'expired'
  where profile_id = p_player_id and state = 'pending' and kind <> 'test';
  v_count := private.remove_from_games(p_player_id,
    array(select private.places_under_ban(p_player_id, 'global', null, null)),
    'You no longer have a place in:',
    'If you''d like to play again, just sign up.');

  update public.profiles set archived_at = now(), archived_by = auth.uid()
  where id = p_player_id;
  return v_count;
end;
$$;

create function public.restore_player(p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  update public.profiles set archived_at = null, archived_by = null
  where id = p_player_id and archived_at is not null;
  if not found then
    raise exception 'NOT_ARCHIVED';
  end if;
end;
$$;

-- ---- 4. No messages while archived --------------------------------------------------------------
-- Every message is written here. Nothing written = null, which the callers
-- accept: they still note the player as told, so an old message doesn't
-- follow once they're back.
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
    and (p.role in ('dm', 'admin') or p_kind not in ('signup_dm', 'dm_reminder', 'dm_roster_change'))
  returning id;
$$;

-- ---- 5. The attendance list -------------------------------------------------------------------------
-- Changed: only the archived_at line.
create or replace function public.attendance_list(p_session_id uuid)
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
    and (su.character_id is not null or a.id is not null
         or (ch.names is not null and p.archived_at is null))
  order by su.character_id is null, lower(p.display_name), p.id;
end;
$$;

-- ---- 6. Permissions ------------------------------------------------------------------------------------
revoke execute on function
  private.restore_on_role(),
  private.restore_on_signup(),
  private.restore_on_character(),
  private.games_to_hand_over(uuid),
  private.check_can_archive(uuid)
  from public, anon, authenticated;
revoke execute on function
  public.archive_blockers(uuid),
  public.preview_archive(uuid),
  public.archive_player(uuid),
  public.restore_player(uuid)
  from public, anon;
grant execute on function
  public.archive_blockers(uuid),
  public.preview_archive(uuid),
  public.archive_player(uuid),
  public.restore_player(uuid)
  to authenticated, service_role;

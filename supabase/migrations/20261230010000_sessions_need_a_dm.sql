-- =============================================================================
-- Upcoming sessions keep a DM (owner decisions, 2026-12-29)
--
--   * A DM or admin can't be set back to player while they have an upcoming
--     published session to run: one that names them, or one that names nobody
--     in a campaign where they're the only DM. role_blockers() lists them.
--   * Upcoming drafts don't stop it: their name comes off, the drafts stay.
--   * An upcoming session can only be published if someone can run it: the DM
--     named on it, or, with nobody named, one of the campaign's DMs. Taking the
--     name off a published session follows the same rule.
--   * Sessions that have started or are cancelled don't count, and keep the name.
--
-- New error codes: ROLE_HAS_SESSIONS (set_role), NO_VALID_DM (saving a session)
-- Needs 20261230000000_leaving_campaign_dms.
-- =============================================================================

-- ---- 1. What stands in the way of a role change -----------------------------------
create function private.sessions_only_they_run(p_profile_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.id from public.sessions s
  where s.status = 'published' and s.starts_at > now()
    and (s.dm_id = p_profile_id
         or (s.dm_id is null
             and exists (select 1 from public.campaign_staff cs
                         where cs.campaign_id = s.campaign_id and cs.profile_id = p_profile_id)
             and not private.campaign_has_dm(s.campaign_id, p_profile_id)));
$$;

-- For admins. named: the session names them, so it needs another name.
-- Otherwise the campaign needs another DM (or the session a name).
create function public.role_blockers(p_profile_id uuid)
returns table (campaign_id uuid, campaign_name text, session_id uuid, title text,
               starts_at timestamptz, venue_timezone text, named boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  return query
    select c.id, c.name, s.id, s.title, s.starts_at, v.timezone, s.dm_id is not null
    from private.sessions_only_they_run(p_profile_id) x(id)
    join public.sessions  s on s.id = x.id
    join public.campaigns c on c.id = s.campaign_id
    join public.venues    v on v.id = s.venue_id
    order by s.starts_at, s.id;
end;
$$;
revoke execute on function public.role_blockers(uuid) from public, anon;
grant  execute on function public.role_blockers(uuid) to authenticated;

create or replace function public.set_role(p_profile_id uuid, p_role public.site_role)
returns public.site_role
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old public.site_role;
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;

  -- Lock every admin row first, so two admins demoting each other at the same
  -- time are serialized and the second one sees the first one's change.
  perform 1 from public.profiles where role = 'admin' for update;

  select role into v_old from public.profiles where id = p_profile_id for update;
  if not found then
    raise exception 'PROFILE_NOT_FOUND';
  end if;

  if v_old = 'admin' and p_role <> 'admin'
     and (select count(*) from public.profiles where role = 'admin') <= 1 then
    raise exception 'LAST_ADMIN';
  end if;

  if v_old <> 'player' and p_role = 'player' then
    if exists (select 1 from private.sessions_only_they_run(p_profile_id)) then
      raise exception 'ROLE_HAS_SESSIONS';
    end if;
    update public.sessions set dm_id = null
    where dm_id = p_profile_id and status = 'draft' and starts_at > now();
  end if;

  update public.profiles set role = p_role where id = p_profile_id;
  return p_role;
end;
$$;

-- ---- 2. Publishing needs a DM ----------------------------------------------------------
create function private.check_session_has_dm()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Only what someone does on the site: scripts and tests may set up anything.
  if auth.uid() is null or new.status <> 'published' or new.starts_at <= now() then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status = 'published' and new.dm_id is not distinct from old.dm_id then
    return new;
  end if;
  if new.dm_id is null then
    if private.campaign_has_dm(new.campaign_id) then
      return new;
    end if;
  else
    -- The lock waits for a role change that is going on right now.
    perform 1 from public.profiles where id = new.dm_id and role in ('dm', 'admin') for share;
    if found then
      return new;
    end if;
  end if;
  raise exception 'NO_VALID_DM';
end;
$$;
create trigger check_session_has_dm
  before insert or update of status, dm_id on public.sessions
  for each row execute function private.check_session_has_dm();

revoke execute on function private.sessions_only_they_run(uuid), private.check_session_has_dm()
  from public, anon, authenticated;

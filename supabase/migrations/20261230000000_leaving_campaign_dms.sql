-- =============================================================================
-- When a co-DM is removed from a campaign (owner decisions, 2026-12-29)
--
--   * Their name comes off the campaign's sessions that haven't started, and
--     those sessions stay as they are otherwise.
--   * Sessions that have started keep their name, but their access to them
--     (editing, signups, players' notes) ends too. Naming them as DM on such a
--     session again gives it back.
--   * Refused if it would leave an upcoming published session with nobody to
--     run it: not named on it, and no other DM in the campaign.
--   * A fill-in DM who was never one of the campaign's DMs isn't affected.
--
-- New error code: LAST_DM_SESSIONS
-- Needs 20261219230000_roles_and_co_dms and 20261227220000_signup_note_messages.
-- =============================================================================

-- ---- 1. Whose access to a past session has ended --------------------------------
create table private.ended_session_dms (
  session_id uuid not null references public.sessions(id) on delete cascade,
  profile_id uuid not null references public.profiles(id) on delete cascade,
  ended_at   timestamptz not null default now(),
  primary key (session_id, profile_id)
);
create index ended_session_dms_profile on private.ended_session_dms (profile_id);
alter table private.ended_session_dms enable row level security;
revoke all on private.ended_session_dms from public, anon, authenticated;

-- Is the caller this session's own DM, with their access still on?
create function private.is_session_dm(p_session_id uuid, p_dm_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_dm_id = (select auth.uid()) and private.is_dm_or_admin()
    and not exists (select 1 from private.ended_session_dms e
                    where e.session_id = p_session_id and e.profile_id = p_dm_id);
$$;
revoke execute on function private.is_session_dm(uuid, uuid) from public, anon;
grant  execute on function private.is_session_dm(uuid, uuid) to authenticated;

create or replace function private.can_manage_session(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_admin() or exists (
    select 1 from public.sessions s
    where s.id = p_session_id
      and (private.is_session_dm(s.id, s.dm_id) or private.is_campaign_staff(s.campaign_id))
  );
$$;

drop policy "sessions: managers read drafts" on public.sessions;
create policy "sessions: managers read drafts" on public.sessions
  for select to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(id, dm_id));

drop policy "sessions: managers update" on public.sessions;
create policy "sessions: managers update" on public.sessions
  for update to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(id, dm_id))
  with check (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(id, dm_id));

drop function private.is_session_dm(uuid);  -- nothing uses the old rule any more

-- For the site: may the signed-in user manage this session?
create function public.manages_session(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.can_manage_session(p_session_id);
$$;
revoke execute on function public.manages_session(uuid) from public, anon;
grant  execute on function public.manages_session(uuid) to authenticated;

-- Named on it again: the access is back.
create function private.session_dm_named()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from private.ended_session_dms where session_id = new.id and profile_id = new.dm_id;
  return null;
end;
$$;
create trigger session_dm_named
  after update of dm_id on public.sessions
  for each row
  when (new.dm_id is not null and new.dm_id is distinct from old.dm_id)
  execute function private.session_dm_named();

-- ---- 2. Is there anyone to run it? -----------------------------------------------
-- p_not: leave this person out, as if they had left or lost the role already.
create function private.campaign_has_dm(p_campaign_id uuid, p_not uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.campaign_staff cs
    join public.profiles p on p.id = cs.profile_id
    where cs.campaign_id = p_campaign_id and p.role in ('dm', 'admin')
      and p.id is distinct from p_not);
$$;

-- ---- 3. Removing a campaign's DM ---------------------------------------------------
create or replace function public.remove_campaign_dm(p_campaign_id uuid, p_profile_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin boolean := private.is_admin();
begin
  if not (v_admin or private.is_campaign_staff(p_campaign_id)) then
    raise exception 'NOT_ALLOWED';
  end if;
  -- Serialize changes to this campaign's DM list.
  perform 1 from public.campaigns where id = p_campaign_id for update;
  if not found then
    raise exception 'CAMPAIGN_NOT_FOUND';
  end if;
  if not private.campaign_has_dm(p_campaign_id, p_profile_id) then
    -- "Last DM" counts staff who still have the dm/admin role, since only they
    -- can run the campaign.
    if not v_admin then
      raise exception 'LAST_DM';
    end if;
    if exists (
      select 1 from public.sessions s
      where s.campaign_id = p_campaign_id and s.status = 'published' and s.starts_at > now()
        and (s.dm_id is null or s.dm_id = p_profile_id)
    ) then
      raise exception 'LAST_DM_SESSIONS';
    end if;
  end if;

  delete from public.campaign_staff
  where campaign_id = p_campaign_id and profile_id = p_profile_id;
  if not found then
    return;  -- a fill-in, or removed already: their sessions stay theirs
  end if;

  -- Sessions are locked in id order, as everywhere else.
  perform 1 from public.sessions
  where campaign_id = p_campaign_id and dm_id = p_profile_id
  order by id
  for update;
  insert into private.ended_session_dms (session_id, profile_id)
  select s.id, p_profile_id from public.sessions s
  where s.campaign_id = p_campaign_id and s.dm_id = p_profile_id and s.starts_at <= now()
  on conflict do nothing;
  update public.sessions set dm_id = null
  where campaign_id = p_campaign_id and dm_id = p_profile_id and starts_at > now();
end;
$$;

revoke execute on function private.campaign_has_dm(uuid, uuid), private.session_dm_named()
  from public, anon, authenticated;

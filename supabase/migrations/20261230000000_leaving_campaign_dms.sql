-- =============================================================================
-- When a DM leaves a campaign: removed as co-DM, or handed it over (owner
-- decisions, 2026-12-29)
--
--   * A removed co-DM's name comes off the campaign's sessions that haven't
--     started, and those sessions stay as they are otherwise. (A hand-over
--     gives them to the new DM, as before.)
--   * Sessions that have started keep their name. They can still open those and
--     read the signups and players' notes there, but no longer change anything.
--     Naming them as DM on such a session again gives that back.
--   * Removing a co-DM is refused if it would leave an upcoming published session with nobody to
--     run it: not named on it, and no other DM in the campaign.
--   * A fill-in DM who was never one of the campaign's DMs isn't affected.
--
-- New error code: LAST_DM_SESSIONS
-- Needs 20261227220000_signup_note_messages and 20261229041500_hand_over_campaign.
-- =============================================================================

-- ---- 1. Who may only read a session they ran --------------------------------
create table private.ended_session_dms (
  session_id uuid not null references public.sessions(id) on delete cascade,
  profile_id uuid not null references public.profiles(id) on delete cascade,
  ended_at   timestamptz not null default now(),
  primary key (session_id, profile_id)
);
create index ended_session_dms_profile on private.ended_session_dms (profile_id);
alter table private.ended_session_dms enable row level security;
revoke all on private.ended_session_dms from public, anon, authenticated;

-- Is the caller this session's own DM, and may they still change it?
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

-- Managers, and whoever ran it and has left the campaign since.
create function private.can_read_session(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.can_manage_session(p_session_id) or (private.is_dm_or_admin() and exists (
    select 1 from public.sessions s
    join private.ended_session_dms e on e.session_id = s.id and e.profile_id = s.dm_id
    where s.id = p_session_id and s.dm_id = (select auth.uid()) and s.starts_at <= now()));
$$;
revoke execute on function private.can_read_session(uuid) from public, anon;
grant  execute on function private.can_read_session(uuid) to authenticated;

drop policy "signups: own or session managers" on public.signups;
create policy "signups: own or session managers" on public.signups
  for select to authenticated
  using (player_id = (select auth.uid()) or private.can_read_session(session_id));

-- The Messages tab: reading, and the reader's own read and archive marks.
create or replace function private.sessions_with_my_notes()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x.session_id
  from (select distinct su.session_id
        from public.signup_notes n join public.signups su on su.id = n.signup_id) x
  where private.can_read_session(x.session_id);
$$;

create or replace function public.mark_signup_notes_read(p_note_ids uuid[])
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.signup_note_status (note_id, profile_id)
  select n.id, (select auth.uid())
  from public.signup_notes n
  join public.signups su on su.id = n.signup_id
  where n.id = any (p_note_ids)
    and private.can_read_session(su.session_id)
  on conflict (note_id, profile_id) do nothing;
$$;

create or replace function public.archive_signup_note(p_note_id uuid, p_archived boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.signup_notes n
    join public.signups su on su.id = n.signup_id
    where n.id = p_note_id and private.can_read_session(su.session_id)
  ) then
    raise exception 'NOTE_NOT_FOUND';
  end if;

  insert into public.signup_note_status (note_id, profile_id, archived_at)
  values (p_note_id, (select auth.uid()), case when p_archived then now() end)
  on conflict (note_id, profile_id) do update set archived_at = excluded.archived_at;
end;
$$;

-- For the site: 'edit', 'read' or null.
create function public.session_access(p_session_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when private.can_manage_session(p_session_id) then 'edit'
              when private.can_read_session(p_session_id) then 'read' end;
$$;
revoke execute on function public.session_access(uuid) from public, anon;
grant  execute on function public.session_access(uuid) to authenticated;

-- Named on it again: they can change it again.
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

-- They've left the campaign: only reading what they ran from here on.
create function private.end_past_sessions(p_campaign_id uuid, p_profile_id uuid)
returns void
language sql
set search_path = ''
as $$
  insert into private.ended_session_dms (session_id, profile_id)
  select s.id, p_profile_id from public.sessions s
  where s.campaign_id = p_campaign_id and s.dm_id = p_profile_id and s.starts_at <= now()
  on conflict do nothing;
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
  perform private.end_past_sessions(p_campaign_id, p_profile_id);
  update public.sessions set dm_id = null
  where campaign_id = p_campaign_id and dm_id = p_profile_id and starts_at > now();
end;
$$;

-- ---- 4. Handing over: as in 20261229041500, plus end_past_sessions() ---------------
create or replace function public.hand_over_campaign(p_campaign_id uuid, p_from uuid, p_to uuid)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids   uuid[];
  v_count int;
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  -- The same lock as adding and removing co-DMs. The new DM's row is locked so
  -- their role can't be taken away halfway.
  perform 1 from public.campaigns where id = p_campaign_id for update;
  perform 1 from public.profiles where id = p_to for share;
  perform private.check_hand_over(p_campaign_id, p_from, p_to);

  insert into public.campaign_staff (campaign_id, profile_id)
  values (p_campaign_id, p_to)
  on conflict do nothing;
  delete from public.campaign_staff
  where campaign_id = p_campaign_id and profile_id = p_from;

  -- Sessions are locked in id order, as everywhere else.
  v_ids := array(
    select s.id from public.sessions s
    where s.id in (select private.sessions_to_hand_over(p_campaign_id, p_from))
    order by s.id
    for update);
  update public.sessions set dm_id = p_to where id = any (v_ids);
  get diagnostics v_count = row_count;
  perform private.end_past_sessions(p_campaign_id, p_from);
  return v_count;
end;
$$;

revoke execute on function private.campaign_has_dm(uuid, uuid), private.session_dm_named(),
  private.end_past_sessions(uuid, uuid)
  from public, anon, authenticated;

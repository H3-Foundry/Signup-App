-- =============================================================================
-- DM and admin guards (before the DM/admin pages are built)
-- =============================================================================
-- Closes four gaps found while auditing what the database enforces for DMs:
--
-- 1. Campaign staff powers now need the 'dm' or 'admin' site role. Before,
--    anyone with a campaign_staff row kept full control of that campaign even
--    after being set back to 'player'. Setting someone's role to 'player' now
--    removes every DM power they had, without deleting their staff rows
--    (so setting them back to 'dm' restores them).
-- 2. A session's own DM (sessions.dm_id, for fill-ins) gets manager rights
--    only while their role is 'dm' or 'admin', for the same reason.
-- 3. sessions.dm_id can only be set to a profile whose role is 'dm' or
--    'admin' (DM_NOT_ELIGIBLE). Before, a campaign DM could name any player
--    as a session's DM, and that player could then read every signup and
--    note to the DM and edit the session. The check runs only when dm_id is
--    set or changed, so demoting a DM doesn't stop others editing their old
--    sessions' other fields.
-- 4. Campaign staff can update only the campaign columns the app edits.
--    Before, the UPDATE grant covered every column, including created_by.
-- 5. public.list_dms(): id and display name of every DM and admin, for the
--    "fill-in DM" picker. DMs can't read other profiles directly (RLS), and
--    DM names are already public on the board. Players get an empty list.
--
-- Error codes added: DM_NOT_ELIGIBLE.
-- =============================================================================

-- ---- 1. staff powers need the dm or admin role ---------------------------------
-- CREATE OR REPLACE keeps the owner and grants (execute for anon,
-- authenticated; RLS policies call it), and every policy and function that
-- calls it picks up the new rule.
create or replace function private.is_campaign_staff(p_campaign_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.campaign_staff cs
    join public.profiles p on p.id = cs.profile_id
    where cs.campaign_id = p_campaign_id
      and cs.profile_id = (select auth.uid())
      and p.role in ('dm', 'admin')
  );
$$;

-- ---- 2. a session's own DM must still be a DM ----------------------------------
create function private.is_session_dm(p_dm_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_dm_id = (select auth.uid()) and private.is_dm_or_admin();
$$;

revoke execute on function private.is_session_dm(uuid) from public, anon;
grant  execute on function private.is_session_dm(uuid) to authenticated;

create or replace function private.can_manage_session(p_session_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_admin() or exists (
    select 1 from public.sessions s
    where s.id = p_session_id
      and (private.is_session_dm(s.dm_id) or private.is_campaign_staff(s.campaign_id))
  );
$$;

drop policy "sessions: managers read drafts" on public.sessions;
create policy "sessions: managers read drafts" on public.sessions for select to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(dm_id));

drop policy "sessions: managers update" on public.sessions;
create policy "sessions: managers update" on public.sessions for update to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(dm_id))
  with check (private.is_admin() or private.is_campaign_staff(campaign_id) or private.is_session_dm(dm_id));

-- ---- 3. sessions.dm_id must be a DM or admin -------------------------------------
-- SECURITY DEFINER so it can read the named profile's role (DMs can't read
-- other profiles through RLS).
create function private.check_session_dm()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.dm_id is not null
     and (tg_op = 'INSERT' or new.dm_id is distinct from old.dm_id)
     and not exists (
       select 1 from public.profiles
       where id = new.dm_id and role in ('dm', 'admin')
     ) then
    raise exception 'DM_NOT_ELIGIBLE'
      using detail = 'A session''s DM must have the dm or admin role.',
            errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke execute on function private.check_session_dm() from public, anon, authenticated;

create trigger check_session_dm
  before insert or update of dm_id on public.sessions
  for each row execute function private.check_session_dm();

-- ---- 4. campaign staff update only the columns the app edits ---------------------
revoke update on public.campaigns from authenticated;
grant update (name, type_id, usual_table_id, status_id,
              priority_open_days_before, priority_open_time,
              general_open_days_before, general_open_time)
  on public.campaigns to authenticated;
-- regular_n / regular_m (phase 2 regulars rule) and created_by are left out
-- on purpose; add regular_n/m here when phase 2 builds the regulars rule.

-- ---- 5. list of DMs for the fill-in DM picker ---------------------------------------
create function public.list_dms()
returns table (id uuid, display_name text)
language sql stable security definer
set search_path = ''
as $$
  select p.id, p.display_name
  from public.profiles p
  where p.role in ('dm', 'admin')
    and private.is_dm_or_admin()
  order by lower(p.display_name), p.id;
$$;

revoke execute on function public.list_dms() from public, anon;
grant  execute on function public.list_dms() to authenticated, service_role;

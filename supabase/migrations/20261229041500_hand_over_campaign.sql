-- =============================================================================
-- Hand over a campaign to another DM (owner request, 2026-12-28)
--
--   * An admin picks the DM who leaves and the DM who takes over, for example
--     when someone falls ill. In one transaction the new DM joins the
--     campaign's DMs, the old one leaves them, and the old DM's sessions in
--     this campaign that haven't started get the new DM.
--   * Sessions that have started keep their DM, and so do sessions run by a
--     co-DM or fill-in, and the old DM's sessions in other campaigns.
--   * The new DM needs the DM or admin role. The old one may have lost it.
--   * Nobody's signup changes, and roles don't change.
--
-- Follows from existing rules: a ban the old DM set on "all campaigns I run"
-- stops covering this campaign, and the new DM's such bans start to.
--
-- Also list_campaign_dms(): the campaign's DMs by name and role, including
-- people set back to player, whose names DMs couldn't see before.
--
-- Error codes: NOT_ALLOWED, CAMPAIGN_NOT_FOUND, SAME_DM, NOT_A_CAMPAIGN_DM,
--   DM_NOT_ELIGIBLE
-- Needs 20261219230000_roles_and_co_dms.
-- =============================================================================

-- ---- 1. The campaign's DMs, with names ---------------------------------------------
-- Same people as can open the campaign's manage page; empty for anyone else.
create function public.list_campaign_dms(p_campaign_id uuid)
returns table (id uuid, display_name text, role public.site_role)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name, p.role
  from public.campaign_staff cs
  join public.profiles p on p.id = cs.profile_id
  where cs.campaign_id = p_campaign_id
    and (private.is_admin() or private.is_campaign_staff(p_campaign_id))
  order by p.role = 'player', lower(p.display_name), p.id;
$$;

-- ---- 2. Which sessions move ------------------------------------------------------------
create function private.sessions_to_hand_over(p_campaign_id uuid, p_from uuid)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select s.id from public.sessions s
  where s.campaign_id = p_campaign_id and s.dm_id = p_from and s.starts_at > now();
$$;

create function private.check_hand_over(p_campaign_id uuid, p_from uuid, p_to uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  if not exists (select 1 from public.campaigns where id = p_campaign_id) then
    raise exception 'CAMPAIGN_NOT_FOUND';
  end if;
  if p_from = p_to then
    raise exception 'SAME_DM';
  end if;
  if not exists (select 1 from public.campaign_staff
                 where campaign_id = p_campaign_id and profile_id = p_from) then
    raise exception 'NOT_A_CAMPAIGN_DM';
  end if;
  if not exists (select 1 from public.profiles where id = p_to and role in ('dm', 'admin')) then
    raise exception 'DM_NOT_ELIGIBLE';
  end if;
end;
$$;

-- To show before the admin confirms. new_dm_place: the new DM is signed up as
-- a player in that session ('confirmed' or 'waitlist'), else null.
create function public.preview_hand_over(p_campaign_id uuid, p_from uuid, p_to uuid)
returns table (title text, starts_at timestamptz, venue_timezone text,
               session_status text, new_dm_place text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.check_hand_over(p_campaign_id, p_from, p_to);
  return query
    select s.title, s.starts_at, v.timezone, s.status::text,
           (select su.status::text from public.signups su
            where su.session_id = s.id and su.player_id = p_to and su.status <> 'cancelled')
    from private.sessions_to_hand_over(p_campaign_id, p_from) x(id)
    join public.sessions s on s.id = x.id
    join public.venues   v on v.id = s.venue_id
    order by s.starts_at, s.id;
end;
$$;

-- ---- 3. The hand-over ----------------------------------------------------------------------
-- Returns how many sessions changed DM.
create function public.hand_over_campaign(p_campaign_id uuid, p_from uuid, p_to uuid)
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
  return v_count;
end;
$$;

-- ---- 4. Permissions ---------------------------------------------------------------------------
revoke execute on function
  private.sessions_to_hand_over(uuid, uuid),
  private.check_hand_over(uuid, uuid, uuid)
  from public, anon, authenticated;
revoke execute on function
  public.list_campaign_dms(uuid),
  public.preview_hand_over(uuid, uuid, uuid),
  public.hand_over_campaign(uuid, uuid, uuid)
  from public, anon;
grant execute on function
  public.list_campaign_dms(uuid),
  public.preview_hand_over(uuid, uuid, uuid),
  public.hand_over_campaign(uuid, uuid, uuid)
  to authenticated, service_role;

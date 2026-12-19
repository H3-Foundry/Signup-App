-- =============================================================================
-- Admin roles page and co-DMs (owner decisions 2026-12-19).
--
-- 1. public.set_role(profile, role): admins change anyone's role (player, dm,
--    admin). Refuses to demote the last admin (LAST_ADMIN), so the site can't
--    be left with nobody able to manage it.
-- 2. public.add_campaign_dm(campaign, profile) and
--    public.remove_campaign_dm(campaign, profile): a campaign's own DMs and
--    admins add or remove its co-DMs. Only people with the dm or admin role can
--    be added (DM_NOT_ELIGIBLE). A DM can't remove the campaign's last DM
--    (LAST_DM); an admin can, for example to hand a campaign over.
--
-- Direct INSERT/DELETE on campaign_staff stays admin-only (existing policies);
-- these functions are the way DMs change it, and they lock the campaign row so
-- two DMs removing each other at the same moment can't both succeed.
--
-- Demoting a DM leaves their campaign_staff rows in place: since migration
-- 20261219180000 those rows give no powers without the dm/admin role, and
-- promoting the person back restores them.
--
-- Error codes added: LAST_ADMIN, LAST_DM, PROFILE_NOT_FOUND, CAMPAIGN_NOT_FOUND.
-- Reused: NOT_ALLOWED, DM_NOT_ELIGIBLE.
-- =============================================================================

-- ---- 1. roles -------------------------------------------------------------------
create function public.set_role(p_profile_id uuid, p_role public.site_role)
returns public.site_role
language plpgsql security definer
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

  update public.profiles set role = p_role where id = p_profile_id;
  return p_role;
end;
$$;

revoke execute on function public.set_role(uuid, public.site_role) from public, anon;
grant  execute on function public.set_role(uuid, public.site_role) to authenticated, service_role;

-- ---- 2. co-DMs ------------------------------------------------------------------
create function public.add_campaign_dm(p_campaign_id uuid, p_profile_id uuid)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if not (private.is_admin() or private.is_campaign_staff(p_campaign_id)) then
    raise exception 'NOT_ALLOWED';
  end if;
  perform 1 from public.campaigns where id = p_campaign_id for update;
  if not found then
    raise exception 'CAMPAIGN_NOT_FOUND';
  end if;
  if not exists (
    select 1 from public.profiles where id = p_profile_id and role in ('dm', 'admin')
  ) then
    raise exception 'DM_NOT_ELIGIBLE';
  end if;
  insert into public.campaign_staff (campaign_id, profile_id)
  values (p_campaign_id, p_profile_id)
  on conflict do nothing;
end;
$$;

create function public.remove_campaign_dm(p_campaign_id uuid, p_profile_id uuid)
returns void
language plpgsql security definer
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
  -- "Last DM" counts staff who still have the dm/admin role, since only they
  -- can run the campaign.
  if not v_admin and not exists (
    select 1
    from public.campaign_staff cs
    join public.profiles p on p.id = cs.profile_id
    where cs.campaign_id = p_campaign_id
      and cs.profile_id <> p_profile_id
      and p.role in ('dm', 'admin')
  ) then
    raise exception 'LAST_DM';
  end if;
  delete from public.campaign_staff
  where campaign_id = p_campaign_id and profile_id = p_profile_id;
end;
$$;

revoke execute on function public.add_campaign_dm(uuid, uuid)    from public, anon;
revoke execute on function public.remove_campaign_dm(uuid, uuid) from public, anon;
grant  execute on function public.add_campaign_dm(uuid, uuid)    to authenticated, service_role;
grant  execute on function public.remove_campaign_dm(uuid, uuid) to authenticated, service_role;

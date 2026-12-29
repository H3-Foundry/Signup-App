-- Roles and co-DMs test for a hosted Supabase project (dev only, never prod).
-- Same shape as the other remote tests: one DO block that creates fake users
-- and data, runs each case as a given user, then RAISES on purpose so the
-- whole block rolls back. Nothing is left behind.
-- Needs migration 20261219230000_roles_and_co_dms.
--
-- Cast (ids end in ...8aN):
--   A, A2 admins     D1 dm, staff of C1     D2, D3 dms, not staff
--   X  staff of C1 but role player (a demoted DM)     P  player
-- Real admins already in the database are made 'dm' inside this block (rolled
-- back at the end) so the "last admin" cases are about A and A2 only.
do $do$
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    execute 'set local role anon';
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_who, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
  end if;
  begin
    execute p_sql into g;
    g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm;
  end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;

-- ---- fixtures (as postgres) --------------------------------------------------
update public.profiles set role = 'dm' where role = 'admin';  -- rolled back
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000008a1','zz-ro-a@example.invalid', '{"full_name":"zz_ro_a","provider_id":"9401","custom_claims":{"global_name":"ZZ Admin"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a2','zz-ro-a2@example.invalid','{"full_name":"zz_ro_a2","provider_id":"9402","custom_claims":{"global_name":"ZZ Admin Two"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a3','zz-ro-d1@example.invalid','{"full_name":"zz_ro_d1","provider_id":"9403","custom_claims":{"global_name":"ZZ DM One"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a4','zz-ro-d2@example.invalid','{"full_name":"zz_ro_d2","provider_id":"9404","custom_claims":{"global_name":"ZZ DM Two"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a5','zz-ro-d3@example.invalid','{"full_name":"zz_ro_d3","provider_id":"9405","custom_claims":{"global_name":"ZZ DM Three"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a6','zz-ro-x@example.invalid', '{"full_name":"zz_ro_x","provider_id":"9406","custom_claims":{"global_name":"ZZ Former DM"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a7','zz-ro-p@example.invalid', '{"full_name":"zz_ro_p","provider_id":"9407","custom_claims":{"global_name":"ZZ Player"}}','{"provider":"discord"}');
update public.profiles set role = 'admin'
  where id in ('00000000-0000-4000-8000-0000000008a1','00000000-0000-4000-8000-0000000008a2');
update public.profiles set role = 'dm'
  where id in ('00000000-0000-4000-8000-0000000008a3','00000000-0000-4000-8000-0000000008a4','00000000-0000-4000-8000-0000000008a5');
insert into public.campaigns(id, name, type_id)
  select '82000000-0000-4000-8000-000000000001', 'ZZ Roles Campaign', id
  from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values
 ('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a3'),
 ('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a6');

-- ---- set_role ---------------------------------------------------------------------
perform pg_temp.t('admin makes P a dm', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role('00000000-0000-4000-8000-0000000008a7', 'dm')::text$$, 'dm');
perform pg_temp.t('admin makes P a player again', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role('00000000-0000-4000-8000-0000000008a7', 'player')::text$$, 'player');
perform pg_temp.t('dm cannot set roles', '00000000-0000-4000-8000-0000000008a3', $$select public.set_role('00000000-0000-4000-8000-0000000008a7', 'dm')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('dm cannot make self admin', '00000000-0000-4000-8000-0000000008a3', $$select public.set_role(auth.uid(), 'admin')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('player cannot set roles', '00000000-0000-4000-8000-0000000008a7', $$select public.set_role(auth.uid(), 'admin')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot call set_role', 'anon', $$select public.set_role('00000000-0000-4000-8000-0000000008a7', 'admin')::text$$, 'ERR: permission denied%');
perform pg_temp.t('direct role update refused', '00000000-0000-4000-8000-0000000008a1', $$update public.profiles set role = 'dm' where id = '00000000-0000-4000-8000-0000000008a7' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('unknown profile', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role(gen_random_uuid(), 'dm')::text$$, 'ERR: PROFILE_NOT_FOUND');
perform pg_temp.t('A demotes A2 (two admins)', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role('00000000-0000-4000-8000-0000000008a2', 'dm')::text$$, 'dm');
perform pg_temp.t('A cannot demote self (last admin)', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role(auth.uid(), 'dm')::text$$, 'ERR: LAST_ADMIN');
perform pg_temp.t('setting the last admin to admin is fine', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role(auth.uid(), 'admin')::text$$, 'admin');
perform pg_temp.t('A promotes A2 back', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role('00000000-0000-4000-8000-0000000008a2', 'admin')::text$$, 'admin');
perform pg_temp.t('A demotes self now that A2 is admin', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role(auth.uid(), 'dm')::text$$, 'dm');
perform pg_temp.t('A (now dm) cannot set roles', '00000000-0000-4000-8000-0000000008a1', $$select public.set_role('00000000-0000-4000-8000-0000000008a7', 'dm')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('A2 restores A', '00000000-0000-4000-8000-0000000008a2', $$select public.set_role('00000000-0000-4000-8000-0000000008a1', 'admin')::text$$, 'admin');
perform pg_temp.t('admin reads every profile role (for the roles page)', '00000000-0000-4000-8000-0000000008a1', $$select count(*)::text from public.profiles where display_name like 'ZZ %'$$, '7');

-- ---- co-DMs -------------------------------------------------------------------------
perform pg_temp.t('D1 (staff) adds D2 as co-DM', '00000000-0000-4000-8000-0000000008a3', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a4')::text$$, '');
perform pg_temp.t('D2 can now edit the campaign', '00000000-0000-4000-8000-0000000008a4', $$update public.campaigns set description = 'ZZ co-DM edit' where id = '82000000-0000-4000-8000-000000000001' returning description$$, 'ZZ co-DM edit');
perform pg_temp.t('adding D2 again is a no-op', '00000000-0000-4000-8000-0000000008a3', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a4')::text || (select count(*) from public.campaign_staff where campaign_id = '82000000-0000-4000-8000-000000000001')$$, '3');
perform pg_temp.t('D1 cannot add a player', '00000000-0000-4000-8000-0000000008a3', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a7')::text$$, 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('D3 (not staff) cannot add self', '00000000-0000-4000-8000-0000000008a5', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', auth.uid())::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('X (demoted staff) cannot add', '00000000-0000-4000-8000-0000000008a6', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a5')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('player cannot add', '00000000-0000-4000-8000-0000000008a7', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a5')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot add', 'anon', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a5')::text$$, 'ERR: permission denied%');
perform pg_temp.t('D1 still cannot insert staff directly', '00000000-0000-4000-8000-0000000008a3', $$insert into public.campaign_staff(campaign_id, profile_id) values ('82000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000008a5') returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('admin adds D3 (admin is not staff)', '00000000-0000-4000-8000-0000000008a1', $$select public.add_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a5')::text$$, '');
perform pg_temp.t('unknown campaign', '00000000-0000-4000-8000-0000000008a1', $$select public.add_campaign_dm(gen_random_uuid(), '00000000-0000-4000-8000-0000000008a5')::text$$, 'ERR: CAMPAIGN_NOT_FOUND');
perform pg_temp.t('D2 removes D3', '00000000-0000-4000-8000-0000000008a4', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a5')::text$$, '');
perform pg_temp.t('D1 removes D2', '00000000-0000-4000-8000-0000000008a3', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a4')::text$$, '');
perform pg_temp.t('D2 can no longer edit', '00000000-0000-4000-8000-0000000008a4', $$update public.campaigns set description = 'x' where id = '82000000-0000-4000-8000-000000000001' returning 1$$, '<null>');
perform pg_temp.t('D1 cannot remove self (last DM; demoted X does not count)', '00000000-0000-4000-8000-0000000008a3', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', auth.uid())::text$$, 'ERR: LAST_DM');
perform pg_temp.t('D3 (not staff) cannot remove D1', '00000000-0000-4000-8000-0000000008a5', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a3')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('D1 removes the demoted X', '00000000-0000-4000-8000-0000000008a3', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a6')::text$$, '');
perform pg_temp.t('admin can remove the last DM', '00000000-0000-4000-8000-0000000008a1', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a3')::text$$, '');
-- (A separate statement: a subquery in the same statement can't see the delete.)
perform pg_temp.t('campaign now has no DMs', '00000000-0000-4000-8000-0000000008a1', $$select count(*)::text from public.campaign_staff where campaign_id = '82000000-0000-4000-8000-000000000001'$$, '0');
perform pg_temp.t('anon cannot remove', 'anon', $$select public.remove_campaign_dm('82000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000008a3')::text$$, 'ERR: permission denied%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

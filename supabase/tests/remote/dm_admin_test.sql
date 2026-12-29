-- DM and admin permissions test for a hosted Supabase project (dev only, never prod).
-- Same shape as signup_test.sql: one DO block that creates fake users and
-- data, runs each case as a given user, then RAISES on purpose so the whole
-- block rolls back. Nothing is left behind.
-- The "error" you get back starts with TEST_RESULTS and holds a JSON array:
-- every entry should have "ok": true.
-- Needs migrations up to 20261225120000_attendance_and_regulars.
--
-- Cast (ids end in ...7aN):
--   A  admin                      D1 dm, staff of campaign C1
--   D2 dm, not staff of C1        F  dm, fill-in DM of session S1 (not staff)
--   X  staff of C1 but role player (a demoted DM)
--   P  player with a signup in S2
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
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000007a1','zz-da-a@example.invalid', '{"full_name":"zz_da_admin","provider_id":"9301","custom_claims":{"global_name":"ZZ Admin"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a2','zz-da-d1@example.invalid','{"full_name":"zz_da_d1","provider_id":"9302","custom_claims":{"global_name":"ZZ DM One"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a3','zz-da-d2@example.invalid','{"full_name":"zz_da_d2","provider_id":"9303","custom_claims":{"global_name":"ZZ DM Two"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a4','zz-da-f@example.invalid', '{"full_name":"zz_da_f","provider_id":"9304","custom_claims":{"global_name":"ZZ Fill-in"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a5','zz-da-x@example.invalid', '{"full_name":"zz_da_x","provider_id":"9305","custom_claims":{"global_name":"ZZ Former DM"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a6','zz-da-p@example.invalid', '{"full_name":"zz_da_p","provider_id":"9306","custom_claims":{"global_name":"ZZ Player"}}','{"provider":"discord"}');
update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000007a1';
update public.profiles set role = 'dm'
  where id in ('00000000-0000-4000-8000-0000000007a2','00000000-0000-4000-8000-0000000007a3','00000000-0000-4000-8000-0000000007a4');
-- X stays 'player' but keeps a staff row below (the demoted-DM case).

insert into public.venues(id, name, timezone)
  values ('70000000-0000-4000-8000-000000000001', 'ZZ DM Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('71000000-0000-4000-8000-000000000001', '70000000-0000-4000-8000-000000000001', 'ZZ DT1'),
 ('71000000-0000-4000-8000-000000000002', '70000000-0000-4000-8000-000000000001', 'ZZ DT2');
insert into public.campaigns(id, name, type_id)
  select '72000000-0000-4000-8000-000000000001', 'ZZ DM Campaign C1', id
  from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values
 ('72000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000007a2'),
 ('72000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000007a5');
insert into public.characters(id, owner_id, name, campaign_id) values
 ('73000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000007a6', 'ZZ P hero', '72000000-0000-4000-8000-000000000001');
-- S1: draft, fill-in DM F. S2: published, P signed up with a note.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status) values
 ('74000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','ZZ DS1 draft','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000007a4','2031-08-03 17:00 America/Chicago','2031-08-03 21:00 America/Chicago',4,'draft'),
 ('74000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001','ZZ DS2','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000007a4','2031-08-10 17:00 America/Chicago','2031-08-10 21:00 America/Chicago',4,'published');
update public.sessions set general_open_at = null, priority_open_at = null
  where id in ('74000000-0000-4000-8000-000000000001','74000000-0000-4000-8000-000000000002');
insert into public.signups(session_id, player_id, character_id, status, note_to_dm) values
 ('74000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000007a6','73000000-0000-4000-8000-000000000001','confirmed','ZZ note');

-- ---- campaigns ------------------------------------------------------------------
perform pg_temp.t('D1 (staff) renames C1', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set name = 'ZZ DM Campaign C1 renamed' where id = '72000000-0000-4000-8000-000000000001' returning name$$, 'ZZ DM Campaign C1 renamed');
perform pg_temp.t('D1 pauses C1', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set status_id = (select id from public.campaign_statuses where key = 'paused') where id = '72000000-0000-4000-8000-000000000001' returning (select key from public.campaign_statuses s where s.id = status_id)$$, 'paused');
perform pg_temp.t('D1 sets open-time defaults', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set general_open_days_before = 0, general_open_time = '10:01' where id = '72000000-0000-4000-8000-000000000001' returning general_open_time::text$$, '10:01:00');
perform pg_temp.t('D1 cannot rewrite created_by', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set created_by = auth.uid() where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('D1 sets the regulars rule', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set regular_n = 2, regular_m = 3 where id = '72000000-0000-4000-8000-000000000001' returning regular_n || ' of ' || regular_m$$, '2 of 3');
perform pg_temp.t('D1 cannot set only one of the two numbers', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set regular_m = null where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: %campaigns_regular_pair%');
perform pg_temp.t('P cannot set the regulars rule', '00000000-0000-4000-8000-0000000007a6', $$update public.campaigns set regular_n = 1, regular_m = 1 where id = '72000000-0000-4000-8000-000000000001' returning 1$$, '<null>');
perform pg_temp.t('D2 (not staff) cannot edit C1', '00000000-0000-4000-8000-0000000007a3', $$update public.campaigns set name = 'hijack' where id = '72000000-0000-4000-8000-000000000001' returning name$$, '<null>');
perform pg_temp.t('X (demoted) cannot edit C1', '00000000-0000-4000-8000-0000000007a5', $$update public.campaigns set name = 'hijack' where id = '72000000-0000-4000-8000-000000000001' returning name$$, '<null>');
perform pg_temp.t('P cannot edit C1', '00000000-0000-4000-8000-0000000007a6', $$update public.campaigns set name = 'hijack' where id = '72000000-0000-4000-8000-000000000001' returning name$$, '<null>');
perform pg_temp.t('P cannot create a campaign', '00000000-0000-4000-8000-0000000007a6', $$insert into public.campaigns(name, type_id) select 'ZZ P camp', id from public.campaign_types where key = 'ongoing' returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('D1 cannot delete C1', '00000000-0000-4000-8000-0000000007a2', $$delete from public.campaigns where id = '72000000-0000-4000-8000-000000000001' returning 1$$, '<null>');
perform pg_temp.t('D1 cannot add staff', '00000000-0000-4000-8000-0000000007a2', $$insert into public.campaign_staff(campaign_id, profile_id) values ('72000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000007a3') returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('admin edits C1 (not staff)', '00000000-0000-4000-8000-0000000007a1', $$update public.campaigns set status_id = (select id from public.campaign_statuses where key = 'active') where id = '72000000-0000-4000-8000-000000000001' returning (select key from public.campaign_statuses s where s.id = status_id)$$, 'active');
perform pg_temp.t('D2 creates a campaign and becomes its staff', '00000000-0000-4000-8000-0000000007a3', $$insert into public.campaigns(id, name, type_id) select '72000000-0000-4000-8000-000000000002', 'ZZ DM Campaign C2', id from public.campaign_types where key = 'one_shot' returning 1::text$$, '1');
perform pg_temp.t('D2 is staff of C2', '00000000-0000-4000-8000-0000000007a3', $$select count(*)::text from public.campaign_staff where campaign_id = '72000000-0000-4000-8000-000000000002' and profile_id = auth.uid()$$, '1');

-- ---- starting level and description (migration 20261219200000) -------------------
perform pg_temp.t('D1 sets starting levels and description', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set start_min_level = 3, start_max_level = 5, description = E'No gunpowder.\nAL rules apply.' where id = '72000000-0000-4000-8000-000000000001' returning start_min_level || '-' || start_max_level || ' ' || length(description)$$, '3-5 29');
perform pg_temp.t('starting levels out of order refused', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set start_min_level = 6 where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: %campaigns_start_level_order%');
perform pg_temp.t('starting level above 20 refused', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set start_max_level = 21 where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: %check constraint%');
perform pg_temp.t('description over 4000 characters refused', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set description = repeat('x', 4001) where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: %check constraint%');
perform pg_temp.t('P cannot edit the description', '00000000-0000-4000-8000-0000000007a6', $$update public.campaigns set description = 'x' where id = '72000000-0000-4000-8000-000000000001' returning 1$$, '<null>');
perform pg_temp.t('anon reads the description', 'anon', $$select description from public.campaigns where id = '72000000-0000-4000-8000-000000000001'$$, E'No gunpowder.\nAL rules apply.');

-- ---- demoted DM (X): staff row kept, powers gone -----------------------------------
perform pg_temp.t('X cannot see draft S1', '00000000-0000-4000-8000-0000000007a5', $$select count(*)::text from public.sessions where id = '74000000-0000-4000-8000-000000000001'$$, '0');
perform pg_temp.t('X cannot read C1 characters', '00000000-0000-4000-8000-0000000007a5', $$select count(*)::text from public.characters where campaign_id = '72000000-0000-4000-8000-000000000001'$$, '0');
perform pg_temp.t('X cannot read C1 signups', '00000000-0000-4000-8000-0000000007a5', $$select count(*)::text from public.signups where session_id = '74000000-0000-4000-8000-000000000002'$$, '0');
perform pg_temp.t('X cannot create a C1 session', '00000000-0000-4000-8000-0000000007a5', $$insert into public.sessions(campaign_id, venue_id, table_id, starts_at, ends_at, seat_cap) values ('72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-09-07 17:00 America/Chicago','2031-09-07 21:00 America/Chicago',4) returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('X cannot block a C1 character', '00000000-0000-4000-8000-0000000007a5', $$select dm_blocked::text from public.set_character_dm_block('73000000-0000-4000-8000-000000000001', true)$$, 'ERR: NOT_ALLOWED');
update public.profiles set role = 'dm' where id = '00000000-0000-4000-8000-0000000007a5';
perform pg_temp.t('X promoted back to dm can edit C1 again', '00000000-0000-4000-8000-0000000007a5', $$update public.campaigns set name = 'ZZ DM Campaign C1' where id = '72000000-0000-4000-8000-000000000001' returning name$$, 'ZZ DM Campaign C1');

-- ---- sessions: staff ----------------------------------------------------------------
perform pg_temp.t('D1 sees draft S1', '00000000-0000-4000-8000-0000000007a2', $$select count(*)::text from public.sessions where id = '74000000-0000-4000-8000-000000000001'$$, '1');
perform pg_temp.t('D1 creates a session (title defaults to campaign name)', '00000000-0000-4000-8000-0000000007a2', $$insert into public.sessions(id, campaign_id, venue_id, table_id, starts_at, ends_at, seat_cap, general_open_at) values ('74000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-09-14 17:00 America/Chicago','2031-09-14 21:00 America/Chicago',5,'2031-09-14 10:01 America/Chicago') returning title || ' / ' || status$$, 'ZZ DM Campaign C1 / draft');
perform pg_temp.t('D1 cannot name a player as session DM (insert)', '00000000-0000-4000-8000-0000000007a2', $$insert into public.sessions(campaign_id, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, general_open_at) values ('72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000007a6','2031-09-21 17:00 America/Chicago','2031-09-21 21:00 America/Chicago',5,'2031-09-21 10:01 America/Chicago') returning 1$$, 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('D1 cannot name a player as session DM (update)', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set dm_id = '00000000-0000-4000-8000-0000000007a6' where id = '74000000-0000-4000-8000-000000000003' returning 1$$, 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('D1 names D2 as fill-in DM', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set dm_id = '00000000-0000-4000-8000-0000000007a3' where id = '74000000-0000-4000-8000-000000000003' returning 1::text$$, '1');
perform pg_temp.t('D1 publishes and raises the cap', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set status = 'published', seat_cap = 6 where id = '74000000-0000-4000-8000-000000000003' returning status || ' ' || seat_cap$$, 'published 6');
perform pg_temp.t('D1 cannot move a session to another campaign', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set campaign_id = '72000000-0000-4000-8000-000000000002' where id = '74000000-0000-4000-8000-000000000003' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('D1 cannot delete a session', '00000000-0000-4000-8000-0000000007a2', $$delete from public.sessions where id = '74000000-0000-4000-8000-000000000003' returning 1$$, '<null>');
perform pg_temp.t('D2 cannot create a session in C1', '00000000-0000-4000-8000-0000000007a3', $$insert into public.sessions(campaign_id, venue_id, table_id, starts_at, ends_at, seat_cap, general_open_at) values ('72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-09-28 17:00 America/Chicago','2031-09-28 21:00 America/Chicago',5,'2031-09-28 10:01 America/Chicago') returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('D1 cancels S3', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set status = 'cancelled' where id = '74000000-0000-4000-8000-000000000003' returning status::text$$, 'cancelled');

-- ---- sessions: fill-in DM (F) --------------------------------------------------------
perform pg_temp.t('F sees draft S1', '00000000-0000-4000-8000-0000000007a4', $$select count(*)::text from public.sessions where id = '74000000-0000-4000-8000-000000000001'$$, '1');
perform pg_temp.t('F reads S2 note', '00000000-0000-4000-8000-0000000007a4', $$select note_to_dm from public.signups where session_id = '74000000-0000-4000-8000-000000000002'$$, 'ZZ note');
perform pg_temp.t('F writes S2 recap', '00000000-0000-4000-8000-0000000007a4', $$update public.sessions set recap = 'ZZ recap' where id = '74000000-0000-4000-8000-000000000002' returning recap$$, 'ZZ recap');
perform pg_temp.t('F cannot hand S1 to a player', '00000000-0000-4000-8000-0000000007a4', $$update public.sessions set dm_id = '00000000-0000-4000-8000-0000000007a6' where id = '74000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('F cannot create a C1 session', '00000000-0000-4000-8000-0000000007a4', $$insert into public.sessions(campaign_id, venue_id, table_id, starts_at, ends_at, seat_cap, general_open_at) values ('72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-10-05 17:00 America/Chicago','2031-10-05 21:00 America/Chicago',5,'2031-10-05 10:01 America/Chicago') returning 1$$, 'ERR: new row violates row-level security%');
update public.profiles set role = 'player' where id = '00000000-0000-4000-8000-0000000007a4';
perform pg_temp.t('F demoted: cannot see draft S1', '00000000-0000-4000-8000-0000000007a4', $$select count(*)::text from public.sessions where id = '74000000-0000-4000-8000-000000000001'$$, '0');
perform pg_temp.t('F demoted: cannot read S2 signups', '00000000-0000-4000-8000-0000000007a4', $$select count(*)::text from public.signups where session_id = '74000000-0000-4000-8000-000000000002'$$, '0');
perform pg_temp.t('F demoted: cannot edit S2', '00000000-0000-4000-8000-0000000007a4', $$update public.sessions set recap = 'x' where id = '74000000-0000-4000-8000-000000000002' returning 1$$, '<null>');
perform pg_temp.t('D1 still edits S2 while its DM is a player', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set description = 'ZZ desc' where id = '74000000-0000-4000-8000-000000000002' returning description$$, 'ZZ desc');
perform pg_temp.t('D1 (campaign DM) writes S2 recap', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set recap = 'ZZ D1 recap' where id = '74000000-0000-4000-8000-000000000002' returning recap$$, 'ZZ D1 recap');
perform pg_temp.t('D2 (not C1 staff) cannot write S2 recap', '00000000-0000-4000-8000-0000000007a3', $$update public.sessions set recap = 'x' where id = '74000000-0000-4000-8000-000000000002' returning 1$$, '<null>');
perform pg_temp.t('D1 clears S2 recap', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set recap = null where id = '74000000-0000-4000-8000-000000000002' returning coalesce(recap, 'none')$$, 'none');
perform pg_temp.t('recap of 10000 chars accepted', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set recap = repeat('x',10000) where id = '74000000-0000-4000-8000-000000000002' returning length(recap)::text$$, '10000');
perform pg_temp.t('recap of 10001 chars refused', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set recap = repeat('x',10001) where id = '74000000-0000-4000-8000-000000000002' returning 1$$, 'ERR: new row for relation "sessions" violates check constraint "sessions_recap_length"%');
perform pg_temp.t('session description of 4001 chars refused', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set description = repeat('x',4001) where id = '74000000-0000-4000-8000-000000000002' returning 1$$, 'ERR: new row for relation "sessions" violates check constraint "sessions_description_length"%');
perform pg_temp.t('blank session title refused', '00000000-0000-4000-8000-0000000007a2', $$update public.sessions set title = '  ' where id = '74000000-0000-4000-8000-000000000002' returning 1$$, 'ERR: new row for relation "sessions" violates check constraint "sessions_title_length"%');
perform pg_temp.t('campaign name of 81 chars refused', '00000000-0000-4000-8000-0000000007a2', $$update public.campaigns set name = repeat('x',81) where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: new row for relation "campaigns" violates check constraint "campaigns_name_length"%');
perform pg_temp.t('admin cannot re-name the demoted F as DM', '00000000-0000-4000-8000-0000000007a1', $$update public.sessions set dm_id = '00000000-0000-4000-8000-0000000007a4' where id = '74000000-0000-4000-8000-000000000003' returning 1$$, 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('admin can clear the DM', '00000000-0000-4000-8000-0000000007a1', $$update public.sessions set dm_id = null where id = '74000000-0000-4000-8000-000000000002' returning coalesce(dm_id::text, 'none')$$, 'none');

-- ---- players and anon ------------------------------------------------------------------
perform pg_temp.t('P cannot see draft S1', '00000000-0000-4000-8000-0000000007a6', $$select count(*)::text from public.sessions where id = '74000000-0000-4000-8000-000000000001'$$, '0');
perform pg_temp.t('P cannot write a recap', '00000000-0000-4000-8000-0000000007a6', $$update public.sessions set recap = 'x' where id = '74000000-0000-4000-8000-000000000002' returning 1$$, '<null>');
perform pg_temp.t('P cannot create a session', '00000000-0000-4000-8000-0000000007a6', $$insert into public.sessions(campaign_id, venue_id, table_id, starts_at, ends_at, seat_cap, general_open_at) values ('72000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-10-12 17:00 America/Chicago','2031-10-12 21:00 America/Chicago',5,'2031-10-12 10:01 America/Chicago') returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('anon cannot update sessions', 'anon', $$update public.sessions set recap = 'x' where id = '74000000-0000-4000-8000-000000000002' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('anon cannot edit campaigns', 'anon', $$update public.campaigns set name = 'x' where id = '72000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: permission denied%');

-- ---- list_dms --------------------------------------------------------------------------
perform pg_temp.t('D1 lists DMs (A, D1, D2, X; not F or P)', '00000000-0000-4000-8000-0000000007a2', $$select string_agg(display_name, ',' order by display_name) from public.list_dms() where display_name like 'ZZ %'$$, 'ZZ Admin,ZZ DM One,ZZ DM Two,ZZ Former DM');
perform pg_temp.t('P gets an empty DM list', '00000000-0000-4000-8000-0000000007a6', $$select count(*)::text from public.list_dms()$$, '0');
perform pg_temp.t('anon cannot call list_dms', 'anon', $$select count(*)::text from public.list_dms()$$, 'ERR: permission denied%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

-- Smoke test for a hosted Supabase project (dev only, never prod).
-- One DO block: it creates fake users and data, runs 41 cases as anon,
-- authenticated users and service_role, then RAISES an exception on purpose so
-- the whole block rolls back. Nothing is left behind.
-- The "error" you get back starts with TEST_RESULTS and holds a JSON array:
-- every entry should have "ok": true.
-- Run it in the dashboard SQL editor or with the Supabase MCP execute_sql tool.
-- Concurrency (simultaneous claims) is not covered here; see tests/local.
do $do$
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    execute 'set local role anon';
  elsif p_who = 'service' then
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    execute 'set local role service_role';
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


-- fixtures (as postgres). Fixed fake UUIDs; everything is rolled back at the end.
insert into public.character_import(source_row,campaign_name,character_name,total_level,class1_level,class1,subclass1,class2_level,class2,participation_status,discord_name)
values (1,'TestCamp','Brin',5,3,'Fighter','Battle Master',2,'Rogue','Regular','zz_test_p1'),
       (2,'TestCamp','Faded',2,2,'Monk',null,null,null,'Inactive','zz_test_p1');
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-00000000000a','zz-admin@example.invalid','{"full_name":"zz_test_admin","provider_id":"9001","custom_claims":{"global_name":"Test Admin"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-00000000000d','zz-dm@example.invalid','{"full_name":"zz_test_dm","provider_id":"9002"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-000000000001','zz-p1@example.invalid','{"full_name":"zz_test_p1","provider_id":"9003"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-000000000002','zz-p2@example.invalid','{"full_name":"zz_test_p2","provider_id":"9004"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-000000000003','zz-p3@example.invalid',null,'{"provider":"discord"}');
update public.profiles set role='admin' where id='00000000-0000-4000-8000-00000000000a';
update public.profiles set role='dm' where id='00000000-0000-4000-8000-00000000000d';
insert into public.venues(id,name,timezone) values ('10000000-0000-4000-8000-000000000001','ZZ Test Venue','America/Chicago');
insert into public.game_tables(id,venue_id,name) values ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','ZZ T1'),('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','ZZ T2');

perform pg_temp.t('profiles created by auth trigger (5)', 'service', $$select count(*)::text from public.profiles where id::text like '00000000-0000-4000-8000-%'$$, '5');
perform pg_temp.t('display name from global_name', 'service', $$select display_name from public.profiles where id='00000000-0000-4000-8000-00000000000a'$$, 'Test Admin');
perform pg_temp.t('DM creates campaign via RLS', '00000000-0000-4000-8000-00000000000d', $$insert into public.campaigns(name,type_id,general_open_days_before,general_open_time) select 'TestCamp', id, 0, '10:01' from public.campaign_types where key='ongoing' returning created_by::text$$, '00000000-0000-4000-8000-00000000000d');
perform pg_temp.t('creator auto-added as staff', 'service', $$select count(*)::text from public.campaign_staff s join public.campaigns c on c.id=s.campaign_id where c.name='TestCamp'$$, '1');
perform pg_temp.t('player cannot create campaign', '00000000-0000-4000-8000-000000000001', $$insert into public.campaigns(name,type_id) select 'X', id from public.campaign_types limit 1 returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('player cannot change own role', '00000000-0000-4000-8000-000000000001', $$update public.profiles set role='admin' where id=auth.uid() returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('player sees only own profile', '00000000-0000-4000-8000-000000000001', $$select count(*)::text from public.profiles$$, '1');
perform pg_temp.t('anon cannot read profiles', 'anon', $$select count(*)::text from public.profiles$$, 'ERR: permission denied%');
-- import attach ran on login? campaign did not exist at login, so expect errors; then admin re-runs
perform pg_temp.t('import rows errored at login (campaign missing then)', 'service', $$select string_agg(state, ',' order by source_row) from public.character_import where discord_name='zz_test_p1'$$, 'error,error');
update public.character_import set state='pending', message=null where discord_name='zz_test_p1';
perform pg_temp.t('admin attach_pending_imports (2)', '00000000-0000-4000-8000-00000000000a', $$select public.attach_pending_imports()::text$$, '2');
perform pg_temp.t('Inactive row -> character inactive', 'service', $$select active::text from public.characters where name='Faded' and owner_id='00000000-0000-4000-8000-000000000001'$$, 'false');
perform pg_temp.t('character_summary for p1', '00000000-0000-4000-8000-000000000001', $$select total_level||' '||classes_text from public.character_summary where name='Brin'$$, '5 Fighter 3 (Battle Master) / Rogue 2');
perform pg_temp.t('player cannot call private fn', '00000000-0000-4000-8000-000000000001', $$select private.attach_import_row_internal(gen_random_uuid(), auth.uid())$$, 'ERR: permission denied%');
perform pg_temp.t('player cannot call admin fn', '00000000-0000-4000-8000-000000000001', $$select public.attach_pending_imports()::text$$, 'ERR: NOT_ALLOWED');

-- sessions: 2 overlapping on different tables, cap 2
perform pg_temp.t('DM creates session (default open time computed)', '00000000-0000-4000-8000-00000000000d', $$insert into public.sessions(id,campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap,status) select '30000000-0000-4000-8000-000000000001', id, '10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001', date_trunc('day', now()) + interval '5 days 23 hours', date_trunc('day', now()) + interval '6 days 3 hours', 2, 'published' from public.campaigns where name='TestCamp' returning (general_open_at at time zone 'America/Chicago')::time::text$$, '10:01:00');
perform pg_temp.t('player cannot create session', '00000000-0000-4000-8000-000000000001', $$insert into public.sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap) select id,'10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002', date_trunc('day', now()) + interval '30 days 23 hours', date_trunc('day', now()) + interval '31 days 3 hours', 3 from public.campaigns where name='TestCamp' returning 1$$, 'ERR: new row violates row-level security%');
perform pg_temp.t('claim before open -> SIGNUPS_NOT_OPEN_YET', '00000000-0000-4000-8000-000000000001', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Brin' and owner_id=auth.uid()))$$, 'ERR: SIGNUPS_NOT_OPEN_YET');
update public.sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id='30000000-0000-4000-8000-000000000001';
insert into public.sessions(id,campaign_id,title,venue_id,table_id,starts_at,ends_at,seat_cap,status) select '30000000-0000-4000-8000-000000000002', id, 'ZZ Side','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002', date_trunc('day', now()) + interval '5 days 23 hours', date_trunc('day', now()) + interval '6 days 3 hours', 4, 'published' from public.campaigns where name='TestCamp';
update public.sessions set priority_open_at='2025-01-01', general_open_at='2025-01-01' where id='30000000-0000-4000-8000-000000000002';
perform pg_temp.t('same-table overlap rejected', 'service', $$insert into public.sessions(campaign_id,venue_id,table_id,starts_at,ends_at,seat_cap) select id,'10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001', date_trunc('day', now()) + interval '6 days', date_trunc('day', now()) + interval '6 days 2 hours', 3 from public.campaigns where name='TestCamp' returning 1$$, 'ERR: conflicting key value violates exclusion constraint%');
-- Since migration 20261218221020 a character can only claim seats in its own campaign.
insert into public.characters(id,owner_id,name,campaign_id) select '40000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000002','Odd',id from public.campaigns where name='TestCamp';
insert into public.characters(id,owner_id,name,campaign_id) select '40000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000003','Ghosty',id from public.campaigns where name='TestCamp';
insert into public.characters(id,owner_id,name) values ('40000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003','Loner');
perform pg_temp.t('anon cannot claim', 'anon', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', gen_random_uuid())$$, 'ERR: permission denied%');
perform pg_temp.t('someone else''s character -> CHARACTER_INVALID', '00000000-0000-4000-8000-000000000001', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Odd'))$$, 'ERR: CHARACTER_INVALID');
perform pg_temp.t('direct insert into signups denied', '00000000-0000-4000-8000-000000000001', $$insert into public.signups(session_id,player_id,character_id,status) values ('30000000-0000-4000-8000-000000000001',auth.uid(),gen_random_uuid(),'confirmed') returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('p1 claims', '00000000-0000-4000-8000-000000000001', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Brin' and owner_id=auth.uid()), 'hi DM')$$, 'confirmed');
perform pg_temp.t('p1 again -> ALREADY_SIGNED_UP', '00000000-0000-4000-8000-000000000001', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Brin' and owner_id=auth.uid()))$$, 'ERR: ALREADY_SIGNED_UP');
perform pg_temp.t('p1 overlapping -> OVERLAPPING_SEAT', '00000000-0000-4000-8000-000000000001', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000002', (select id from public.characters where name='Brin' and owner_id=auth.uid()))$$, 'ERR: OVERLAPPING_SEAT');
perform pg_temp.t('p2 takes last seat', '00000000-0000-4000-8000-000000000002', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Odd'))$$, 'confirmed');
perform pg_temp.t('p3 -> SESSION_FULL', '00000000-0000-4000-8000-000000000003', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Ghosty'))$$, 'ERR: SESSION_FULL');
perform pg_temp.t('alternatives offered', '00000000-0000-4000-8000-000000000003', $$select string_agg(title||':'||seats_left, ',') from public.open_overlapping_sessions('30000000-0000-4000-8000-000000000001')$$, 'ZZ Side:4');
perform pg_temp.t('DM cannot lower cap below confirmed', '00000000-0000-4000-8000-00000000000d', $$update public.sessions set seat_cap=1 where id='30000000-0000-4000-8000-000000000001' returning 1$$, 'ERR: CAP_BELOW_CONFIRMED');
perform pg_temp.t('anon board counts', 'anon', $$select seats_taken||'/'||seat_cap from public.session_board where id='30000000-0000-4000-8000-000000000001'$$, '2/2');
perform pg_temp.t('anon roster names', 'anon', $$select string_agg(player_name||'/'||character_name, ',' order by created_at) from public.session_roster where session_id='30000000-0000-4000-8000-000000000001'$$, 'zz_test_p1/Brin,zz_test_p2/Odd');
perform pg_temp.t('anon cannot read signups', 'anon', $$select count(*)::text from public.signups$$, 'ERR: permission denied%');
perform pg_temp.t('p3 sees no signups', '00000000-0000-4000-8000-000000000003', $$select count(*)::text from public.signups$$, '0');
perform pg_temp.t('DM sees note', '00000000-0000-4000-8000-00000000000d', $$select string_agg(note_to_dm, ',') from public.signups where note_to_dm is not null$$, 'hi DM');
perform pg_temp.t('p2 cannot cancel p1 signup', '00000000-0000-4000-8000-000000000002', $$select status::text from public.cancel_signup((select id from public.signups where character_id=(select id from public.characters where name='Brin')))$$, 'ERR: SIGNUP_NOT_FOUND');
perform pg_temp.t('p1 cancels', '00000000-0000-4000-8000-000000000001', $$select status::text from public.cancel_signup((select id from public.signups where player_id=auth.uid()))$$, 'cancelled');
perform pg_temp.t('DM cannot block a character outside their campaign', '00000000-0000-4000-8000-00000000000d', $$select dm_blocked::text from public.set_character_dm_block('40000000-0000-4000-8000-000000000004', true)$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('DM blocks Ghosty', '00000000-0000-4000-8000-00000000000d', $$select dm_blocked::text from public.set_character_dm_block('40000000-0000-4000-8000-000000000003', true)$$, 'true');
perform pg_temp.t('player cannot unblock via UPDATE', '00000000-0000-4000-8000-000000000003', $$update public.characters set dm_blocked=false returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('blocked char -> CHARACTER_BLOCKED', '00000000-0000-4000-8000-000000000003', $$select status::text from public.claim_seat('30000000-0000-4000-8000-000000000001', (select id from public.characters where name='Ghosty'))$$, 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('player cannot read import table', '00000000-0000-4000-8000-000000000001', $$select count(*)::text from public.character_import$$, '0');
perform pg_temp.t('service_role reads signups', 'service', $$select count(*)::text from public.signups where session_id='30000000-0000-4000-8000-000000000001'$$, '2');


  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

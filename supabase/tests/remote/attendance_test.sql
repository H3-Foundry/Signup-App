-- Attendance and regulars test for a hosted Supabase project (dev only).
-- Same shape as waitlist_test.sql: one DO block that creates fake users and
-- data, makes the calls as each kind of user, then RAISES on purpose so
-- everything rolls back. The "error" starts with TEST_RESULTS and holds a JSON
-- array: every entry should have "ok": true.
-- Needs migrations up to 20261225120000_attendance_and_regulars.
-- Cast: A admin; D DM of campaign C; F fill-in DM of sessions 1 and 20 only;
-- D2 DM of campaign C2 only; P1-P4 players in C; P5 player in C2.
do $do$
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who = 'postgres' then
    null;  -- for functions app users can't call
  elsif p_who = 'anon' then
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
 ('00000000-0000-4000-8000-0000000009a1','zz-at1@example.invalid','{"full_name":"zz_at_a","provider_id":"9501"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a2','zz-at2@example.invalid','{"full_name":"zz_at_d","provider_id":"9502"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a3','zz-at3@example.invalid','{"full_name":"zz_at_f","provider_id":"9503"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a4','zz-at4@example.invalid','{"full_name":"zz_at_d2","provider_id":"9504"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a5','zz-at5@example.invalid','{"full_name":"zz_at_p1","provider_id":"9505"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a6','zz-at6@example.invalid','{"full_name":"zz_at_p2","provider_id":"9506"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a7','zz-at7@example.invalid','{"full_name":"zz_at_p3","provider_id":"9507"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a8','zz-at8@example.invalid','{"full_name":"zz_at_p4","provider_id":"9508"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a9','zz-at9@example.invalid','{"full_name":"zz_at_p5","provider_id":"9509"}','{"provider":"discord"}');
update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000009a1';
update public.profiles set role = 'dm' where id in ('00000000-0000-4000-8000-0000000009a2','00000000-0000-4000-8000-0000000009a3','00000000-0000-4000-8000-0000000009a4');
insert into public.venues(id, name, timezone) values ('90000000-0000-4000-8000-000000000001', 'ZZ Attendance Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','ZZ T1'), ('91000000-0000-4000-8000-000000000002','90000000-0000-4000-8000-000000000001','ZZ T2');
insert into public.campaigns(id, name, type_id)
  select x.id::uuid, x.name, t.id from public.campaign_types t,
  (values ('92000000-0000-4000-8000-00000000000a','ZZ Attendance C'), ('92000000-0000-4000-8000-00000000000b','ZZ Attendance C2')) x(id, name) where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values ('92000000-0000-4000-8000-00000000000a','00000000-0000-4000-8000-0000000009a2'), ('92000000-0000-4000-8000-00000000000b','00000000-0000-4000-8000-0000000009a4');
insert into public.characters(id, owner_id, name, campaign_id) values
 ('93000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a5','ZZ AT 1','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000009a6','ZZ AT 2','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000009a7','ZZ AT 3','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000009a8','ZZ AT 4','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000009a9','ZZ AT 5','92000000-0000-4000-8000-00000000000b'),
 ('93000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000009a7','ZZ AT 3b','92000000-0000-4000-8000-00000000000a');
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status) values
 ('94000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-00000000000a','ZZ A1','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a3','2025-01-05 17:00 America/Chicago','2025-01-05 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-00000000000a','ZZ A2','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-01-12 17:00 America/Chicago','2025-01-12 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000003','92000000-0000-4000-8000-00000000000a','ZZ A3','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-01-19 17:00 America/Chicago','2025-01-19 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000004','92000000-0000-4000-8000-00000000000a','ZZ A4','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-01-26 17:00 America/Chicago','2025-01-26 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000005','92000000-0000-4000-8000-00000000000a','ZZ A5','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-02-02 17:00 America/Chicago','2025-02-02 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000006','92000000-0000-4000-8000-00000000000a','ZZ A6','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-02-09 17:00 America/Chicago','2025-02-09 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000007','92000000-0000-4000-8000-00000000000a','ZZ A7','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002',null,'2025-02-09 17:00 America/Chicago','2025-02-09 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000008','92000000-0000-4000-8000-00000000000a','ZZ A8','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-02-16 17:00 America/Chicago','2025-02-16 21:00 America/Chicago',4,'cancelled'),
 ('94000000-0000-4000-8000-000000000009','92000000-0000-4000-8000-00000000000a','ZZ A9','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2025-02-23 17:00 America/Chicago','2025-02-23 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000020','92000000-0000-4000-8000-00000000000a','ZZ A20','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a3','2031-03-09 17:00 America/Chicago','2031-03-09 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000030','92000000-0000-4000-8000-00000000000b','ZZ A30','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2031-03-16 17:00 America/Chicago','2031-03-16 21:00 America/Chicago',4,'published');
update public.sessions set priority_open_at = '2025-01-01', general_open_at = '2031-03-09 10:01 America/Chicago' where id = '94000000-0000-4000-8000-000000000020';
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values
 ('94000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000009a8','93000000-0000-4000-8000-000000000004','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000009a8','93000000-0000-4000-8000-000000000004','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000007','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000009','00000000-0000-4000-8000-0000000009a5','93000000-0000-4000-8000-000000000001','confirmed','2025-01-01'),
 ('94000000-0000-4000-8000-000000000009','00000000-0000-4000-8000-0000000009a6','93000000-0000-4000-8000-000000000002','confirmed','2025-01-01');

-- ---- entering attendance
perform pg_temp.t('D lists: seat holders first, then others with a character', '00000000-0000-4000-8000-0000000009a2', $$select string_agg(display_name||':'||character_names||':'||had_seat||':'||coalesce(came::text,'-'), ' | ' order by had_seat desc, display_name) from public.attendance_list('94000000-0000-4000-8000-000000000001')$$, 'zz_at_p1:ZZ AT 1:true:- | zz_at_p2:ZZ AT 2:true:- | zz_at_p3:ZZ AT 3, ZZ AT 3b:false:- | zz_at_p4:ZZ AT 4:false:-');
perform pg_temp.t('P1 cannot list', '00000000-0000-4000-8000-0000000009a5', $$select count(*)::text from public.attendance_list('94000000-0000-4000-8000-000000000001')$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('D2 (other DM) cannot list', '00000000-0000-4000-8000-0000000009a4', $$select count(*)::text from public.attendance_list('94000000-0000-4000-8000-000000000001')$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot list', 'anon', $$select count(*)::text from public.attendance_list('94000000-0000-4000-8000-000000000001')$$, 'ERR: permission denied%');
perform pg_temp.t('P1 cannot save', '00000000-0000-4000-8000-0000000009a5', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('D2 cannot save', '00000000-0000-4000-8000-0000000009a4', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot save', 'anon', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'ERR: permission denied%');
perform pg_temp.t('D cannot write the table directly', '00000000-0000-4000-8000-0000000009a2', $$insert into public.attendance_sheets(campaign_id, session_id) values ('92000000-0000-4000-8000-00000000000a','94000000-0000-4000-8000-000000000001') returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('a seat holder left out is refused', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array[]::uuid[])::text$$, 'ERR: ATTENDANCE_INCOMPLETE');
perform pg_temp.t('same player both ways is refused', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array['00000000-0000-4000-8000-0000000009a6']::uuid[])::text$$, 'ERR: ATTENDANCE_CONFLICT');
perform pg_temp.t('player with no character in the campaign is refused', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6','00000000-0000-4000-8000-0000000009a9']::uuid[], array[]::uuid[])::text$$, 'ERR: ATTENDANCE_NOT_IN_CAMPAIGN');
perform pg_temp.t('unknown session (admin)', '00000000-0000-4000-8000-0000000009a1', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000999', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array[]::uuid[])::text$$, 'ERR: SESSION_NOT_FOUND');
perform pg_temp.t('session not started yet', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000020', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array[]::uuid[])::text$$, 'ERR: SESSION_NOT_STARTED');
perform pg_temp.t('cancelled session', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000008', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array[]::uuid[])::text$$, 'ERR: SESSION_NOT_PUBLISHED');
perform pg_temp.t('refused saves left nothing', 'postgres', $$select count(*)::text from public.attendance_sheets where campaign_id='92000000-0000-4000-8000-00000000000a'$$, '0');
perform pg_temp.t('D saves, with a walk-in', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a7']::uuid[], array['00000000-0000-4000-8000-0000000009a6']::uuid[])::text$$, 'saved');
perform pg_temp.t('stored as entered, stamped with D', '00000000-0000-4000-8000-0000000009a2', $$select string_agg(right(a.player_id::text,1)||a.came, ' ' order by a.player_id)||' '||(select right(marked_by::text,1) from public.attendance_sheets where session_id='94000000-0000-4000-8000-000000000001') from public.attendance a join public.attendance_sheets s on s.id=a.sheet_id where s.session_id='94000000-0000-4000-8000-000000000001'$$, '5true 6false 7true 2');
perform pg_temp.t('F (fill-in DM of the session) corrects it', '00000000-0000-4000-8000-0000000009a3', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000001', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'saved');
perform pg_temp.t('correction replaced the sheet', '00000000-0000-4000-8000-0000000009a2', $$select string_agg(right(a.player_id::text,1)||a.came, ' ' order by a.player_id) from public.attendance a join public.attendance_sheets s on s.id=a.sheet_id where s.session_id='94000000-0000-4000-8000-000000000001'$$, '5true 6true');
perform pg_temp.t('still one sheet, now by F', '00000000-0000-4000-8000-0000000009a1', $$select count(*)||' '||max(right(marked_by::text,1)) from public.attendance_sheets where session_id='94000000-0000-4000-8000-000000000001'$$, '1 3');
perform pg_temp.t('F cannot save a session they do not run', '00000000-0000-4000-8000-0000000009a3', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000002', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('admin saves another session', '00000000-0000-4000-8000-0000000009a1', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000002', array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[], array[]::uuid[])::text$$, 'saved');

-- ---- who can read it
perform pg_temp.t('P1 reads only their own rows', '00000000-0000-4000-8000-0000000009a5', $$select count(*)||' '||count(distinct player_id) from public.attendance$$, '2 1');
perform pg_temp.t('P1 reads no sheets', '00000000-0000-4000-8000-0000000009a5', $$select count(*)::text from public.attendance_sheets$$, '0');
perform pg_temp.t('P3 (not on a sheet) reads nothing', '00000000-0000-4000-8000-0000000009a7', $$select count(*)::text from public.attendance$$, '0');
perform pg_temp.t('F reads only the sheet of their session', '00000000-0000-4000-8000-0000000009a3', $$select count(*)::text from public.attendance_sheets$$, '1');
perform pg_temp.t('D2 reads nothing', '00000000-0000-4000-8000-0000000009a4', $$select count(*)::text from public.attendance$$, '0');
perform pg_temp.t('anon cannot read', 'anon', $$select count(*)::text from public.attendance$$, 'ERR: permission denied%');
perform pg_temp.t('app users cannot ask about any player', '00000000-0000-4000-8000-0000000009a2', $$select is_regular::text from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, 'ERR: permission denied%');

-- ---- the rule: S1-S6 are weekly game days, S7 a second table on S6 day, S20 the next session
perform pg_temp.t('2 days marked: nobody can reach 3', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 2 came 2 nobody');
perform pg_temp.t('D marks S3: P1 came, P2 did not', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000003', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array['00000000-0000-4000-8000-0000000009a6']::uuid[])::text$$, 'saved');
perform pg_temp.t('3 of 3 already makes a regular', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 3 came 3 regular');
perform pg_temp.t('P2 has 2 of 3', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '3/4 days 3 came 2');
perform pg_temp.t('a signup alone never counts (P4 has a seat in S4, unmarked)', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a8')$$, '3/4 days 3 came 0');
perform pg_temp.t('D marks S4: P2 and P4 came', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000004', array['00000000-0000-4000-8000-0000000009a6','00000000-0000-4000-8000-0000000009a8']::uuid[], array['00000000-0000-4000-8000-0000000009a5']::uuid[])::text$$, 'saved');
perform pg_temp.t('P1 3 of 4, stays regular', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('P2 3 of 4, regular', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('D marks S5: P2 and P4 came; S1 drops out of the window', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000005', array['00000000-0000-4000-8000-0000000009a6','00000000-0000-4000-8000-0000000009a8']::uuid[], array['00000000-0000-4000-8000-0000000009a5']::uuid[])::text$$, 'saved');
perform pg_temp.t('P1 now 2 of the last 4', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 4 came 2');
perform pg_temp.t('P2 still 3 of the last 4', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('only days before the session count (asked for S3)', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 2 came 2 nobody');
perform pg_temp.t('D marks S6; the other table that day (S7) is unmarked', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000006', array['00000000-0000-4000-8000-0000000009a5']::uuid[], array[]::uuid[])::text$$, 'saved');
perform pg_temp.t('so that day is left out', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 4 came 2');
perform pg_temp.t('D marks S7: P2 and P3 came', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000007', array['00000000-0000-4000-8000-0000000009a6','00000000-0000-4000-8000-0000000009a7']::uuid[], array[]::uuid[])::text$$, 'saved');
perform pg_temp.t('both tables count as one day: P1', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 4 came 2');
perform pg_temp.t('both tables count as one day: P2', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('P3 came once', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a7')$$, '3/4 days 4 came 1');
perform pg_temp.t('a player from outside the campaign', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a9')$$, '3/4 days 4 came 0');
perform pg_temp.t('D cancels S5 after marking it: it no longer counts', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set status = 'cancelled' where id = '94000000-0000-4000-8000-000000000005' returning 1::text$$, '1');
perform pg_temp.t('window reaches back to S2', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '3/4 days 4 came 3 regular');
update public.sessions set status = 'published' where id = '94000000-0000-4000-8000-000000000005';
perform pg_temp.t('D marks S9 (nobody came)', '00000000-0000-4000-8000-0000000009a2', $$select 'saved' || public.save_attendance('94000000-0000-4000-8000-000000000009', array[]::uuid[], array['00000000-0000-4000-8000-0000000009a5','00000000-0000-4000-8000-0000000009a6']::uuid[])::text$$, 'saved');
perform pg_temp.t('a day nobody came to is left out', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '3/4 days 4 came 3 regular');

-- ---- N and M
perform pg_temp.t('campaign 2 of 4', '00000000-0000-4000-8000-0000000009a2', $$update public.campaigns set regular_n = 2, regular_m = 4 where id = '92000000-0000-4000-8000-00000000000a' returning 1::text$$, '1');
perform pg_temp.t('campaign numbers apply', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a5')$$, '2/4 days 4 came 2 regular');
perform pg_temp.t('session 4 of 4 overrides the campaign', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set regular_n = 4, regular_m = 4 where id = '94000000-0000-4000-8000-000000000020' returning 1::text$$, '1');
perform pg_temp.t('enough history, nobody qualifies', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a6')$$, '4/4 days 4 came 3 nobody');
perform pg_temp.t('F (fill-in) sets numbers on their own session', '00000000-0000-4000-8000-0000000009a3', $$update public.sessions set regular_n = 1, regular_m = 2 where id = '94000000-0000-4000-8000-000000000020' returning regular_n||' of '||regular_m$$, '1 of 2');
perform pg_temp.t('session numbers apply', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000020','00000000-0000-4000-8000-0000000009a7')$$, '1/2 days 2 came 1 regular');
perform pg_temp.t('F cannot set them on another session', '00000000-0000-4000-8000-0000000009a3', $$update public.sessions set regular_n = 1, regular_m = 2 where id = '94000000-0000-4000-8000-000000000002' returning 1$$, '<null>');
perform pg_temp.t('F cannot set them on the campaign', '00000000-0000-4000-8000-0000000009a3', $$update public.campaigns set regular_n = 1, regular_m = 2 where id = '92000000-0000-4000-8000-00000000000a' returning 1$$, '<null>');
perform pg_temp.t('P1 cannot set them', '00000000-0000-4000-8000-0000000009a5', $$update public.sessions set regular_n = 1, regular_m = 1 where id = '94000000-0000-4000-8000-000000000020' returning 1$$, '<null>');
perform pg_temp.t('N above M refused', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set regular_n = 5, regular_m = 4 where id = '94000000-0000-4000-8000-000000000020' returning 1$$, 'ERR: %sessions_regular_order%');
perform pg_temp.t('only one number refused', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set regular_n = null where id = '94000000-0000-4000-8000-000000000020' returning 1$$, 'ERR: %sessions_regular_pair%');
perform pg_temp.t('zero refused', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set regular_n = 0 where id = '94000000-0000-4000-8000-000000000020' returning 1$$, 'ERR: %check constraint%');
perform pg_temp.t('back to the default', '00000000-0000-4000-8000-0000000009a2', $$update public.sessions set regular_n = null, regular_m = null where id = '94000000-0000-4000-8000-000000000020' returning 1::text$$, '1');

-- ---- history from before the app (no session), campaign C2
perform pg_temp.t('no history at all', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000030','00000000-0000-4000-8000-0000000009a9')$$, '3/4 days 0 came 0 nobody');
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-00000000000'||g)::uuid, '92000000-0000-4000-8000-00000000000b', date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('95000000-0000-4000-8000-00000000000'||g)::uuid, '00000000-0000-4000-8000-0000000009a9', true from generate_series(1,4) g where g <> 2;
insert into public.attendance(sheet_id, player_id, came) values ('95000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000009a8', true);
perform pg_temp.t('history counts', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-000000000030','00000000-0000-4000-8000-0000000009a9')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('history is not on the public board', 'anon', $$select count(*)::text from public.session_board where campaign_id = '92000000-0000-4000-8000-00000000000b' and starts_at < '2026-01-01'$$, '0');
perform pg_temp.t('F, no DM of C2, cannot read it', '00000000-0000-4000-8000-0000000009a3', $$select count(*)::text from public.attendance_sheets where campaign_id = '92000000-0000-4000-8000-00000000000b'$$, '0');
perform pg_temp.t('its DM can', '00000000-0000-4000-8000-0000000009a4', $$select count(*)::text from public.attendance_sheets where campaign_id = '92000000-0000-4000-8000-00000000000b'$$, '4');
perform pg_temp.t('a sheet needs a session or a date', 'postgres', $$insert into public.attendance_sheets(campaign_id) values ('92000000-0000-4000-8000-00000000000b') returning 1$$, 'ERR: %attendance_sheets_session_or_date%');
perform pg_temp.t('a sheet cannot name another campaign than its session', 'postgres', $$insert into public.attendance_sheets(campaign_id, session_id) values ('92000000-0000-4000-8000-00000000000b','94000000-0000-4000-8000-000000000020') returning 1$$, 'ERR: %foreign key%');

-- ---- signing up early (more in early_signup_test.sql; needs its migration)
perform pg_temp.t('P2, a regular, can sign up before the general opening', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000020','93000000-0000-4000-8000-000000000002')$$, 'confirmed');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

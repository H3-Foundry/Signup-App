-- join_waitlist() / leave_waitlist() test for a hosted Supabase project (dev only).
-- Same shape as switch_test.sql: one DO block that creates fake users and
-- data, makes the board's calls as each kind of user, then RAISES on purpose
-- so everything rolls back. The "error" starts with TEST_RESULTS and holds a
-- JSON array: every entry should have "ok": true.
-- Needs migrations up to 20261222230000_waitlist_offers.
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
 ('00000000-0000-4000-8000-0000000008a1','zz-wl1@example.invalid','{"full_name":"zz_wl_p1","provider_id":"9401"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a2','zz-wl2@example.invalid','{"full_name":"zz_wl_p2","provider_id":"9402"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a3','zz-wl3@example.invalid','{"full_name":"zz_wl_p3","provider_id":"9403"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a4','zz-wl4@example.invalid','{"full_name":"zz_wl_p4","provider_id":"9404"}','{"provider":"discord"}');
insert into public.venues(id, name, timezone) values ('80000000-0000-4000-8000-000000000001', 'ZZ Waitlist Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('81000000-0000-4000-8000-000000000001','80000000-0000-4000-8000-000000000001','ZZ T1'), ('81000000-0000-4000-8000-000000000002','80000000-0000-4000-8000-000000000001','ZZ T2');
insert into public.campaigns(id, name, type_id)
  select x.id::uuid, x.name, t.id from public.campaign_types t,
  (values ('82000000-0000-4000-8000-00000000000a','ZZ Waitlist A'), ('82000000-0000-4000-8000-00000000000b','ZZ Waitlist B')) x(id, name) where t.key = 'ongoing';
-- Characters 1-4 belong to p1-p4. 5: p2's second. 6: p4's, blocked. 7: p4's, other campaign.
insert into public.characters(id, owner_id, name, campaign_id, dm_blocked) values
 ('83000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000008a1','ZZ WL 1','82000000-0000-4000-8000-00000000000a',false),
 ('83000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000008a2','ZZ WL 2','82000000-0000-4000-8000-00000000000a',false),
 ('83000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000008a3','ZZ WL 3','82000000-0000-4000-8000-00000000000a',false),
 ('83000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000008a4','ZZ WL 4','82000000-0000-4000-8000-00000000000a',false),
 ('83000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000008a2','ZZ WL 5','82000000-0000-4000-8000-00000000000a',false),
 ('83000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000008a4','ZZ WL 6','82000000-0000-4000-8000-00000000000a',true),
 ('83000000-0000-4000-8000-000000000007','00000000-0000-4000-8000-0000000008a4','ZZ WL 7','82000000-0000-4000-8000-00000000000b',false);
-- W1 has 1 seat. W2 overlaps it (4 seats). W3 has started. W4 is a draft.
-- W5 is full but opens later.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('84000000-0000-4000-8000-000000000001','82000000-0000-4000-8000-00000000000a','ZZ W1','80000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001','2031-09-06 17:00 America/Chicago','2031-09-06 21:00 America/Chicago',1,'published','2025-01-01','2025-01-01'),
 ('84000000-0000-4000-8000-000000000002','82000000-0000-4000-8000-00000000000a','ZZ W2','80000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000002','2031-09-06 18:00 America/Chicago','2031-09-06 22:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('84000000-0000-4000-8000-000000000003','82000000-0000-4000-8000-00000000000a','ZZ W3','80000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001',now() - interval '1 hour',now() + interval '3 hours',1,'published','2025-01-01','2025-01-01'),
 ('84000000-0000-4000-8000-000000000004','82000000-0000-4000-8000-00000000000a','ZZ W4','80000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001','2031-09-13 17:00 America/Chicago','2031-09-13 21:00 America/Chicago',1,'draft','2025-01-01','2025-01-01'),
 ('84000000-0000-4000-8000-000000000005','82000000-0000-4000-8000-00000000000a','ZZ W5','80000000-0000-4000-8000-000000000001','81000000-0000-4000-8000-000000000001','2031-09-20 17:00 America/Chicago','2031-09-20 21:00 America/Chicago',1,'published','2025-01-01','2025-01-01');
update public.sessions set priority_open_at = '2031-09-15 10:00 America/Chicago', general_open_at = '2031-09-15 10:00 America/Chicago' where id = '84000000-0000-4000-8000-000000000005';
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values
 ('84000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000008a1','83000000-0000-4000-8000-000000000001','confirmed', now() - interval '2 days'),
 ('84000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000008a1','83000000-0000-4000-8000-000000000001','confirmed', now() - interval '2 days');
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values
 ('84000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000008a2','83000000-0000-4000-8000-000000000002','waitlist', 1);

-- ---- joining ----------------------------------------------------------------------
perform pg_temp.t('anon cannot join', 'anon', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000001')$$, 'ERR: permission denied%');
perform pg_temp.t('anon cannot leave', 'anon', $$select status::text from public.leave_waitlist(gen_random_uuid())$$, 'ERR: permission denied%');
perform pg_temp.t('internal check is not callable', '00000000-0000-4000-8000-0000000008a1', $$select private.lock_and_check_signup('00000000-0000-4000-8000-0000000008a1','84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000001')::text$$, 'ERR: permission denied%');
perform pg_temp.t('join while seats are open -> SEATS_AVAILABLE', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002')$$, 'ERR: SEATS_AVAILABLE');
perform pg_temp.t('p1 takes the only seat', '00000000-0000-4000-8000-0000000008a1', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('seated player joins -> ALREADY_SIGNED_UP', '00000000-0000-4000-8000-0000000008a1', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000001')$$, 'ERR: ALREADY_SIGNED_UP');
perform pg_temp.t('p2 joins', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002',' keep me posted ')$$, 'waitlist');
perform pg_temp.t('p2 joins again -> ALREADY_ON_WAITLIST', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000005')$$, 'ERR: ALREADY_ON_WAITLIST');
perform pg_temp.t('p3 takes a seat in overlapping W2', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000002','83000000-0000-4000-8000-000000000003')$$, 'confirmed');
perform pg_temp.t('p3 may still wait for W1', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('someone else''s character -> CHARACTER_INVALID', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000001')$$, 'ERR: CHARACTER_INVALID');
perform pg_temp.t('blocked character -> CHARACTER_BLOCKED', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000006')$$, 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('other campaign -> CHARACTER_WRONG_CAMPAIGN', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000007')$$, 'ERR: CHARACTER_WRONG_CAMPAIGN');
perform pg_temp.t('p4 joins', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000004')$$, 'waitlist');
perform pg_temp.t('started session -> SESSION_STARTED', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000003','83000000-0000-4000-8000-000000000004')$$, 'ERR: SESSION_STARTED');
perform pg_temp.t('draft session -> SESSION_NOT_OPEN', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000004','83000000-0000-4000-8000-000000000004')$$, 'ERR: SESSION_NOT_OPEN');
perform pg_temp.t('before signups open -> SIGNUPS_NOT_OPEN_YET', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000005','83000000-0000-4000-8000-000000000004')$$, 'ERR: SIGNUPS_NOT_OPEN_YET');

-- ---- order and visibility ---------------------------------------------------------
perform pg_temp.t('public line is in join order', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:ZZ WL 2,2:ZZ WL 3,3:ZZ WL 4');
perform pg_temp.t('confirmed seat has no position', 'anon', $$select waitlist_position::text from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'confirmed'$$, '<null>');
perform pg_temp.t('waiting players take no seat', 'anon', $$select seats_taken||'/'||seats_left from public.session_board where id = '84000000-0000-4000-8000-000000000001'$$, '1/0');
perform pg_temp.t('p3 can''t read p2''s row or note', '00000000-0000-4000-8000-0000000008a3', $$select count(*)::text from public.signups where player_id = '00000000-0000-4000-8000-0000000008a2'$$, '0');
perform pg_temp.t('player cannot reorder the line', '00000000-0000-4000-8000-0000000008a4', $$update public.signups set waitlist_rank = 0 where player_id = auth.uid() returning id::text$$, 'ERR: permission denied%');
perform pg_temp.t('claim while full -> SESSION_FULL', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002')$$, 'ERR: SESSION_FULL');
perform pg_temp.t('...and p2 keeps the place', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:ZZ WL 2,2:ZZ WL 3,3:ZZ WL 4');

-- ---- leaving ----------------------------------------------------------------------
perform pg_temp.t('p4 can''t remove p2', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.leave_waitlist((select signup_id from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and waitlist_position = 1))$$, 'ERR: NOT_ON_WAITLIST');
perform pg_temp.t('leave can''t give up a confirmed seat', '00000000-0000-4000-8000-0000000008a1', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'ERR: NOT_ON_WAITLIST');
perform pg_temp.t('leave after the start -> SESSION_STARTED', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'ERR: SESSION_STARTED');
perform pg_temp.t('p2 leaves', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('the others move up', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:ZZ WL 3,2:ZZ WL 4');
perform pg_temp.t('p2 rejoins at the bottom', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002','second try')$$, 'waitlist');
perform pg_temp.t('line after rejoining', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:ZZ WL 3,2:ZZ WL 4,3:ZZ WL 2');

-- ---- a freed seat goes down the line (deadlines: waitlist_offers_test.sql) ---------
perform pg_temp.t('p1 cancels; the seat is held for p3', '00000000-0000-4000-8000-0000000008a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('p3 holds an overlapping seat -> OVERLAPPING_SEAT', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000003')$$, 'ERR: OVERLAPPING_SEAT');
perform pg_temp.t('p2 is not next -> SEAT_HELD', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002')$$, 'ERR: SEAT_HELD');
perform pg_temp.t('p3 switches from W2', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000002' and status <> 'cancelled'),'84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000003')$$, 'confirmed');
perform pg_temp.t('W2 seat was freed', 'anon', $$select seats_left::text from public.session_board where id = '84000000-0000-4000-8000-000000000002'$$, '4');
perform pg_temp.t('p3 cancels; the seat is held for p4', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('p3 waits again (so p2 won''t be the only one)', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.join_waitlist('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p4 declines by leaving', '00000000-0000-4000-8000-0000000008a4', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('p2 takes it with another character', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000005')$$, 'confirmed');
perform pg_temp.t('one live row, note kept, rank cleared', '00000000-0000-4000-8000-0000000008a2', $$select count(*)||'/'||min(note_to_dm)||'/'||min(character_id::text)||'/'||count(waitlist_rank) from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'$$, '1/second try/83000000-0000-4000-8000-000000000005/0');
perform pg_temp.t('p3 leaves', '00000000-0000-4000-8000-0000000008a3', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '84000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('the line is empty', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '84000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, 'none');
perform pg_temp.t('p2 claims again -> ALREADY_SIGNED_UP', '00000000-0000-4000-8000-0000000008a2', $$select status::text from public.claim_seat('84000000-0000-4000-8000-000000000001','83000000-0000-4000-8000-000000000002')$$, 'ERR: ALREADY_SIGNED_UP');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

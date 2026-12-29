-- Signup and cancel test for a hosted Supabase project (dev only, never prod).
-- Same shape as profile_test.sql: one DO block that creates fake users and
-- data, calls claim_seat() and cancel_signup() as each kind of user (the calls
-- the board makes in src/app/signup-actions.ts), checks every refusal code,
-- then RAISES on purpose so the whole block rolls back. Nothing is left behind.
-- The "error" you get back starts with TEST_RESULTS and holds a JSON array:
-- every entry should have "ok": true.
-- Needs migration 20261219050000_cancel_locks_at_start (SESSION_STARTED on cancel).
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
-- Players p1, p2, p3. Campaigns: A (active), B (active), P (paused).
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000005a1','zz-sp1@example.invalid','{"full_name":"zz_sign_p1","provider_id":"9201"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000005a2','zz-sp2@example.invalid','{"full_name":"zz_sign_p2","provider_id":"9202"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000005a3','zz-sp3@example.invalid','{"full_name":"zz_sign_p3","provider_id":"9203"}','{"provider":"discord"}');
insert into public.venues(id, name, timezone)
  values ('60000000-0000-4000-8000-000000000001', 'ZZ Signup Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('61000000-0000-4000-8000-000000000001', '60000000-0000-4000-8000-000000000001', 'ZZ T1'),
 ('61000000-0000-4000-8000-000000000002', '60000000-0000-4000-8000-000000000001', 'ZZ T2');
insert into public.campaigns(id, name, type_id)
  select x.id::uuid, x.name, t.id
  from (values ('62000000-0000-4000-8000-00000000000a', 'ZZ Signup A'),
               ('62000000-0000-4000-8000-00000000000b', 'ZZ Signup B'),
               ('62000000-0000-4000-8000-00000000000c', 'ZZ Signup Paused')) x(id, name)
  cross join (select id from public.campaign_types where key = 'ongoing') t;
update public.campaigns set status_id = (select id from public.campaign_statuses where key = 'paused')
  where id = '62000000-0000-4000-8000-00000000000c';
-- Characters (ids fixed so cases can name them).
insert into public.characters(id, owner_id, name, campaign_id, active, dm_blocked) values
 ('63000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000005a1','ZZ P1 A',      '62000000-0000-4000-8000-00000000000a', true,  false),
 ('63000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000005a2','ZZ P2 A',      '62000000-0000-4000-8000-00000000000a', true,  false),
 ('63000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000005a3','ZZ P3 A',      '62000000-0000-4000-8000-00000000000a', true,  false),
 ('63000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000005a3','ZZ P3 B',      '62000000-0000-4000-8000-00000000000b', true,  false),
 ('63000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000005a3','ZZ P3 off',    '62000000-0000-4000-8000-00000000000a', false, false),
 ('63000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000005a3','ZZ P3 blocked','62000000-0000-4000-8000-00000000000a', true,  true),
 ('63000000-0000-4000-8000-000000000007','00000000-0000-4000-8000-0000000005a3','ZZ P3 paused', '62000000-0000-4000-8000-00000000000c', true,  false);
-- Sessions, all far in the future (Central time). S1 and S2 overlap on
-- different tables. S1 has 2 seats.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('64000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-00000000000a','ZZ S1 (2 seats)','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','2031-06-07 17:00 America/Chicago','2031-06-07 21:00 America/Chicago',2,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000002','62000000-0000-4000-8000-00000000000a','ZZ S2 overlaps S1','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000002','2031-06-07 18:00 America/Chicago','2031-06-07 22:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000003','62000000-0000-4000-8000-00000000000a','ZZ S3','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','2031-06-14 17:00 America/Chicago','2031-06-14 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000004','62000000-0000-4000-8000-00000000000c','ZZ S4 paused campaign','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','2031-06-21 17:00 America/Chicago','2031-06-21 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000005','62000000-0000-4000-8000-00000000000a','ZZ S5 not open yet','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','2031-06-28 17:00 America/Chicago','2031-06-28 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000006','62000000-0000-4000-8000-00000000000a','ZZ S6 starts later','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000002','2031-07-05 17:00 America/Chicago','2031-07-05 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('64000000-0000-4000-8000-000000000007','62000000-0000-4000-8000-00000000000a','ZZ S7 draft','60000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000002','2031-07-12 17:00 America/Chicago','2031-07-12 21:00 America/Chicago',4,'draft','2025-01-01','2025-01-01');
update public.sessions set priority_open_at = '2031-06-27 10:00 America/Chicago', general_open_at = '2031-06-27 10:00 America/Chicago'
  where id = '64000000-0000-4000-8000-000000000005';

-- ---- claim_seat: success and every refusal -------------------------------------
perform pg_temp.t('anon cannot claim', 'anon', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000001')$$, 'ERR: permission denied%');
perform pg_temp.t('p1 claims S1', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000001','  hi DM  ')$$, 'confirmed');
perform pg_temp.t('note is trimmed', '00000000-0000-4000-8000-0000000005a1', $$select note_to_dm from public.signups where player_id = auth.uid()$$, 'hi DM');
perform pg_temp.t('p1 again -> ALREADY_SIGNED_UP', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000001')$$, 'ERR: ALREADY_SIGNED_UP');
perform pg_temp.t('p1 overlapping S2 -> OVERLAPPING_SEAT', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000002','63000000-0000-4000-8000-000000000001')$$, 'ERR: OVERLAPPING_SEAT');
perform pg_temp.t('p2 takes the last seat', '00000000-0000-4000-8000-0000000005a2', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000002')$$, 'confirmed');
perform pg_temp.t('p3 -> SESSION_FULL', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000003')$$, 'ERR: SESSION_FULL');
perform pg_temp.t('board shows S1 full', 'anon', $$select seats_taken || '/' || seat_cap || ' left ' || seats_left from public.session_board where id = '64000000-0000-4000-8000-000000000001'$$, '2/2 left 0');
perform pg_temp.t('p3 uses p1''s character -> CHARACTER_INVALID', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000001')$$, 'ERR: CHARACTER_INVALID');
perform pg_temp.t('inactive character -> CHARACTER_INVALID', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000005')$$, 'ERR: CHARACTER_INVALID');
perform pg_temp.t('blocked character -> CHARACTER_BLOCKED', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000006')$$, 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('character from campaign B -> CHARACTER_WRONG_CAMPAIGN', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000004')$$, 'ERR: CHARACTER_WRONG_CAMPAIGN');
perform pg_temp.t('paused campaign -> CAMPAIGN_NOT_OPEN', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000004','63000000-0000-4000-8000-000000000007')$$, 'ERR: CAMPAIGN_NOT_OPEN');
perform pg_temp.t('before general open -> SIGNUPS_NOT_OPEN_YET', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000005','63000000-0000-4000-8000-000000000003')$$, 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('draft session -> SESSION_NOT_OPEN', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000007','63000000-0000-4000-8000-000000000003')$$, 'ERR: SESSION_NOT_OPEN');
perform pg_temp.t('unknown session -> SESSION_NOT_FOUND', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat(gen_random_uuid(),'63000000-0000-4000-8000-000000000003')$$, 'ERR: SESSION_NOT_FOUND');
perform pg_temp.t('p3 claims S3 (valid)', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000003')$$, 'confirmed');

-- ---- reads the board makes ------------------------------------------------------
perform pg_temp.t('p1 sees only own live signups', '00000000-0000-4000-8000-0000000005a1', $$select count(*)::text from public.signups where status <> 'cancelled' and session_id in ('64000000-0000-4000-8000-000000000001','64000000-0000-4000-8000-000000000003')$$, '1');
perform pg_temp.t('anon cannot read signups', 'anon', $$select count(*)::text from public.signups$$, 'ERR: permission denied%');

-- ---- cancel_signup --------------------------------------------------------------
perform pg_temp.t('p2 cannot cancel p1''s signup', '00000000-0000-4000-8000-0000000005a2', $$select status::text from public.cancel_signup((select id from public.signups where character_id = '63000000-0000-4000-8000-000000000001'))$$, 'ERR: SIGNUP_NOT_FOUND');
perform pg_temp.t('anon cannot cancel', 'anon', $$select status::text from public.cancel_signup(gen_random_uuid())$$, 'ERR: permission denied%');
perform pg_temp.t('p1 cancels own', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and status = 'confirmed'))$$, 'cancelled');
perform pg_temp.t('p1 cancels again -> ALREADY_CANCELLED', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid()))$$, 'ERR: ALREADY_CANCELLED');
perform pg_temp.t('board frees the seat', 'anon', $$select seats_left::text from public.session_board where id = '64000000-0000-4000-8000-000000000001'$$, '1');
perform pg_temp.t('p1 can now take overlapping S2', '00000000-0000-4000-8000-0000000005a1', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000002','63000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p3 takes the freed S1 seat', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000003')$$, 'confirmed');

-- ---- after the session starts: no claims, no cancels ----------------------------
perform pg_temp.t('p2 claims S6', '00000000-0000-4000-8000-0000000005a2', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000006','63000000-0000-4000-8000-000000000002')$$, 'confirmed');
update public.sessions set starts_at = now() - interval '1 hour', ends_at = now() + interval '3 hours'
  where id = '64000000-0000-4000-8000-000000000006';
perform pg_temp.t('cancel after start -> SESSION_STARTED', '00000000-0000-4000-8000-0000000005a2', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '64000000-0000-4000-8000-000000000006'))$$, 'ERR: SESSION_STARTED');
perform pg_temp.t('signup still confirmed', '00000000-0000-4000-8000-0000000005a2', $$select status::text from public.signups where player_id = auth.uid() and session_id = '64000000-0000-4000-8000-000000000006'$$, 'confirmed');
perform pg_temp.t('claim after start -> SESSION_STARTED', '00000000-0000-4000-8000-0000000005a3', $$select status::text from public.claim_seat('64000000-0000-4000-8000-000000000006','63000000-0000-4000-8000-000000000003')$$, 'ERR: SESSION_STARTED');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

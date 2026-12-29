-- switch_seat() test for a hosted Supabase project (dev only, never prod).
-- Same shape as signup_test.sql: one DO block that creates fake users and
-- data, calls switch_seat() as each kind of user (the call the board makes in
-- src/app/signup-actions.ts), checks every refusal and that a failed switch
-- keeps the old seat, then RAISES on purpose so the whole block rolls back.
-- Nothing is left behind. The "error" you get back starts with TEST_RESULTS
-- and holds a JSON array: every entry should have "ok": true.
-- Needs migration 20261222190000_switch_seat.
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
 ('00000000-0000-4000-8000-0000000007a1','zz-sw1@example.invalid','{"full_name":"zz_sw_p1","provider_id":"9301"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a2','zz-sw2@example.invalid','{"full_name":"zz_sw_p2","provider_id":"9302"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000007a3','zz-sw3@example.invalid','{"full_name":"zz_sw_p3","provider_id":"9303"}','{"provider":"discord"}');
insert into public.venues(id, name, timezone)
  values ('70000000-0000-4000-8000-000000000001', 'ZZ Switch Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('71000000-0000-4000-8000-000000000001', '70000000-0000-4000-8000-000000000001', 'ZZ T1'),
 ('71000000-0000-4000-8000-000000000002', '70000000-0000-4000-8000-000000000001', 'ZZ T2'),
 ('71000000-0000-4000-8000-000000000003', '70000000-0000-4000-8000-000000000001', 'ZZ T3');
insert into public.campaigns(id, name, type_id)
  select '72000000-0000-4000-8000-00000000000a', 'ZZ Switch A', id
  from public.campaign_types where key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id) values
 ('73000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000007a1','ZZ SW P1','72000000-0000-4000-8000-00000000000a'),
 ('73000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000007a2','ZZ SW P2','72000000-0000-4000-8000-00000000000a'),
 ('73000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000007a3','ZZ SW P3','72000000-0000-4000-8000-00000000000a');
-- X1, X2, X3 overlap (three tables). X2 has 1 seat. X4 is a week later.
-- X6 has started; X7 overlaps it and starts later.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('74000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-00000000000a','ZZ X1','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','2031-08-02 17:00 America/Chicago','2031-08-02 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('74000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-00000000000a','ZZ X2 (1 seat)','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002','2031-08-02 18:00 America/Chicago','2031-08-02 22:00 America/Chicago',1,'published','2025-01-01','2025-01-01'),
 ('74000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-00000000000a','ZZ X3','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000003','2031-08-02 17:00 America/Chicago','2031-08-02 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('74000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-00000000000a','ZZ X4 next week','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','2031-08-09 17:00 America/Chicago','2031-08-09 21:00 America/Chicago',4,'published','2025-01-01','2025-01-01'),
 ('74000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-00000000000a','ZZ X6 started','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001',now() - interval '1 hour',now() + interval '3 hours',4,'published','2025-01-01','2025-01-01'),
 ('74000000-0000-4000-8000-000000000007','72000000-0000-4000-8000-00000000000a','ZZ X7 overlaps X6','70000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000002',now() + interval '1 hour',now() + interval '5 hours',4,'published','2025-01-01','2025-01-01');
-- p3 already holds a seat in the started session (claim_seat would refuse now).
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values
 ('74000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-0000000007a3','73000000-0000-4000-8000-000000000003','confirmed', now() - interval '2 days');

-- ---- switch_seat ------------------------------------------------------------------
perform pg_temp.t('anon cannot switch', 'anon', $$select status::text from public.switch_seat(gen_random_uuid(),'74000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001')$$, 'ERR: permission denied%');
perform pg_temp.t('p1 claims X1', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.claim_seat('74000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 fills X2', '00000000-0000-4000-8000-0000000007a2', $$select status::text from public.claim_seat('74000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000002')$$, 'confirmed');
perform pg_temp.t('switch into full X2 -> SESSION_FULL', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001')$$, 'ERR: SESSION_FULL');
perform pg_temp.t('failed switch keeps the X1 seat', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.signups where player_id = auth.uid() and session_id = '74000000-0000-4000-8000-000000000001'$$, 'confirmed');
perform pg_temp.t('p1 switches X1 -> X3', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000003','73000000-0000-4000-8000-000000000001',' see you ')$$, 'confirmed');
perform pg_temp.t('old X1 seat is cancelled', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.signups where player_id = auth.uid() and session_id = '74000000-0000-4000-8000-000000000001'$$, 'cancelled');
perform pg_temp.t('note carried to the new seat (trimmed)', '00000000-0000-4000-8000-0000000007a1', $$select note_to_dm from public.signups where player_id = auth.uid() and session_id = '74000000-0000-4000-8000-000000000003'$$, 'see you');
perform pg_temp.t('p1 holds exactly one confirmed seat', '00000000-0000-4000-8000-0000000007a1', $$select count(*)::text from public.signups where player_id = auth.uid() and status = 'confirmed'$$, '1');
perform pg_temp.t('board frees the X1 seat', 'anon', $$select seats_left::text from public.session_board where id = '74000000-0000-4000-8000-000000000001'$$, '4');
perform pg_temp.t('to a non-overlapping session -> NOT_OVERLAPPING', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000004','73000000-0000-4000-8000-000000000001')$$, 'ERR: NOT_OVERLAPPING');
perform pg_temp.t('to the same session -> SWITCH_SAME_SESSION', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000003','73000000-0000-4000-8000-000000000001')$$, 'ERR: SWITCH_SAME_SESSION');
perform pg_temp.t('p2 uses p1''s signup -> SWITCH_FROM_INVALID', '00000000-0000-4000-8000-0000000007a2', $$select status::text from public.switch_seat((select id from public.signups where character_id = '73000000-0000-4000-8000-000000000001' and status = 'confirmed'),'74000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000002')$$, 'ERR: SWITCH_FROM_INVALID');
perform pg_temp.t('from a cancelled signup -> SWITCH_FROM_INVALID', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'cancelled'),'74000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001')$$, 'ERR: SWITCH_FROM_INVALID');
perform pg_temp.t('with someone else''s character -> CHARACTER_INVALID', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000002')$$, 'ERR: CHARACTER_INVALID');
perform pg_temp.t('...and keeps the X3 seat', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.signups where player_id = auth.uid() and session_id = '74000000-0000-4000-8000-000000000003'$$, 'confirmed');
perform pg_temp.t('switch back X3 -> X1 (re-signup after cancel)', '00000000-0000-4000-8000-0000000007a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('old session started -> SESSION_STARTED', '00000000-0000-4000-8000-0000000007a3', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = 'confirmed'),'74000000-0000-4000-8000-000000000007','73000000-0000-4000-8000-000000000003')$$, 'ERR: SESSION_STARTED');
perform pg_temp.t('...and keeps the started seat', '00000000-0000-4000-8000-0000000007a3', $$select status::text from public.signups where player_id = auth.uid() and session_id = '74000000-0000-4000-8000-000000000006'$$, 'confirmed');
perform pg_temp.t('unknown signup -> SWITCH_FROM_INVALID', '00000000-0000-4000-8000-0000000007a3', $$select status::text from public.switch_seat(gen_random_uuid(),'74000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000003')$$, 'ERR: SWITCH_FROM_INVALID');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

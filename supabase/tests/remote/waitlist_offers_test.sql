-- Timed waitlist offers, for a hosted Supabase project (dev only).
-- Same shape as waitlist_test.sql: one DO block that creates fake users and
-- data, then RAISES on purpose so everything rolls back. The "error" starts
-- with TEST_RESULTS and holds a JSON array: every entry should have "ok": true.
-- Time can't pass inside one transaction, so the test moves deadlines and
-- start times instead.
-- Needs migration 20261222230000_waitlist_offers.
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

-- Checks something as postgres (tables players can't read).
execute $cf$create function pg_temp.p(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;
-- The timer's work, for this test's session only.
execute $cf$create function pg_temp.tick(p uuid) returns void language plpgsql as $f$
begin perform 1 from public.sessions where id = p for update; perform private.advance_waitlist(p); end $f$$cf$;

-- ---- fixtures (as postgres) --------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000009a1','zz-of1@example.invalid','{"full_name":"zz_of_p1","provider_id":"9501"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a2','zz-of2@example.invalid','{"full_name":"zz_of_p2","provider_id":"9502"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a3','zz-of3@example.invalid','{"full_name":"zz_of_p3","provider_id":"9503"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a4','zz-of4@example.invalid','{"full_name":"zz_of_p4","provider_id":"9504"}','{"provider":"discord"}');
insert into public.venues(id, name, timezone) values ('90000000-0000-4000-8000-000000000001', 'ZZ Offers Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','ZZ T1'), ('91000000-0000-4000-8000-000000000002','90000000-0000-4000-8000-000000000001','ZZ T2');
insert into public.campaigns(id, name, type_id)
  select x.id::uuid, x.name, t.id from public.campaign_types t,
  (values ('92000000-0000-4000-8000-00000000000a','ZZ Offers A'), ('92000000-0000-4000-8000-00000000000b','ZZ Offers B')) x(id, name) where t.key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id) values
 ('93000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a1','OF1','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000009a2','OF2','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000009a3','OF3','92000000-0000-4000-8000-00000000000a'),
 ('93000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000009a4','OF4','92000000-0000-4000-8000-00000000000a');
-- O1: one seat, years away. O2 overlaps it. The timer job itself never sees
-- these rows, because nothing here is committed.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('94000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-00000000000a','ZZ O1','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','2031-09-07 17:00 America/Chicago','2031-09-07 21:00 America/Chicago',1,'published','2025-01-01','2025-01-01'),
 ('94000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-00000000000a','ZZ O2','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002','2031-09-07 17:00 America/Chicago','2031-09-07 21:00 America/Chicago',1,'published','2025-01-01','2025-01-01');


perform pg_temp.p('both settings start off', $$select bool_or(waitlist_auto_seat or waitlist_overnight)::text from public.profiles where id::text like '00000000-0000-4000-8000-0000000009a_'$$, 'false');

-- ---- deadlines: Sunday 2031-09-07, 5 PM ------------------------------------------
perform pg_temp.p('Friday 1 PM -> 5 PM', $$select to_char(private.offer_deadline('2031-09-05 13:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-05 17:00');
perform pg_temp.p('Friday 6 PM -> 10 PM exactly', $$select to_char(private.offer_deadline('2031-09-05 18:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-05 22:00');
perform pg_temp.p('Friday 8 PM -> 2 h, then Saturday 11 AM', $$select to_char(private.offer_deadline('2031-09-05 20:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 11:00');
perform pg_temp.p('Friday 11 PM -> Saturday 1 PM', $$select to_char(private.offer_deadline('2031-09-05 23:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 13:00');
perform pg_temp.p('Saturday 3 AM -> 1 PM', $$select to_char(private.offer_deadline('2031-09-06 03:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 13:00');
perform pg_temp.p('Saturday 8 PM -> Sunday 10 AM (1 h on game day)', $$select to_char(private.offer_deadline('2031-09-06 20:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 10:00');
perform pg_temp.p('Saturday 9:30 PM -> Sunday 10 AM', $$select to_char(private.offer_deadline('2031-09-06 21:30 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 10:00');
perform pg_temp.p('Sunday 2 AM -> 10 AM', $$select to_char(private.offer_deadline('2031-09-07 02:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 10:00');
perform pg_temp.p('Sunday 11 AM -> 12 PM', $$select to_char(private.offer_deadline('2031-09-07 11:00 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 12:00');
perform pg_temp.p('Sunday 3:30 PM -> 4 PM cutoff', $$select to_char(private.offer_deadline('2031-09-07 15:30 America/Chicago','2031-09-07 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 16:00');
perform pg_temp.p('clocks go back overnight: Sat 8 PM -> Sun 10 AM', $$select to_char(private.offer_deadline('2031-11-01 20:00 America/Chicago','2031-11-02 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-11-02 10:00');
perform pg_temp.p('clocks go forward overnight: Sat 11 PM -> Sun 10 AM', $$select to_char(private.offer_deadline('2031-03-08 23:00 America/Chicago','2031-03-09 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-03-09 10:00');
perform pg_temp.p('morning game: cutoff wins', $$select to_char(private.offer_deadline('2031-09-06 20:00 America/Chicago','2031-09-07 09:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-07 08:00');

-- ---- when messages go out --------------------------------------------------------
perform pg_temp.p('daytime: right away', $$select to_char(private.waitlist_send_time('2031-09-05 13:00 America/Chicago','2031-09-05 17:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-05 13:00');
perform pg_temp.p('11 PM: at 9 AM', $$select to_char(private.waitlist_send_time('2031-09-05 23:00 America/Chicago','2031-09-06 13:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 09:00');
perform pg_temp.p('3 AM: at 9 AM', $$select to_char(private.waitlist_send_time('2031-09-06 03:00 America/Chicago','2031-09-06 13:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 09:00');
perform pg_temp.p('10 PM exactly: at 9 AM', $$select to_char(private.waitlist_send_time('2031-09-05 22:00 America/Chicago','2031-09-06 13:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 09:00');
perform pg_temp.p('9 AM exactly: right away', $$select to_char(private.waitlist_send_time('2031-09-06 09:00 America/Chicago','2031-09-06 13:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 09:00');
perform pg_temp.p('morning game, deadline 8 AM: right away', $$select to_char(private.waitlist_send_time('2031-09-06 23:00 America/Chicago','2031-09-07 08:00 America/Chicago','America/Chicago') at time zone 'America/Chicago','YYYY-MM-DD HH24:MI')$$, '2031-09-06 23:00');

-- ---- an offer --------------------------------------------------------------------
perform pg_temp.t('p1 takes the seat', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 joins', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000002')$$, 'waitlist');
perform pg_temp.t('p3 joins', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p4 joins', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000004')$$, 'waitlist');
perform pg_temp.p('no offer while full', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'none');
perform pg_temp.t('p1 cancels', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('the seat is held for p2', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF2');
perform pg_temp.t('board: 0 taken, 1 held, 0 left', 'anon', $$select seats_taken||'/'||seats_held||'/'||seats_left from public.session_board where id='94000000-0000-4000-8000-000000000001'$$, '0/1/0');
perform pg_temp.p('p2 got one message', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind='waitlist_offer'$$, '1/1');
perform pg_temp.p('it names the session, the deadline and the consequence', $$select (body like '%"ZZ O1" (Sun, Sep 7, 5:00 PM)%' and body like '%held for you until **%' and body like '%<t:%:R>%' and body like '%bottom of the waitlist%')::text from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2'$$, 'true');
insert into private.settings(key, value) values ('site_url', 'https://zz.example.invalid/') on conflict (key) do update set value = excluded.value;
perform pg_temp.p('links open the page for that session', $$select private.session_link('94000000-0000-4000-8000-000000000001', 'Take it')$$, 'Take it here: <https://zz.example.invalid/sessions/94000000-0000-4000-8000-000000000001>');
perform pg_temp.p('the message expires with the offer', $$select (m.expires_at=o.expires_at)::text from public.waitlist_offers o join public.discord_messages m on m.id=o.message_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'true');
perform pg_temp.p('the message waits for the morning if needed', $$select (m.next_attempt_at=private.waitlist_send_time(now(), o.expires_at, 'America/Chicago'))::text from public.waitlist_offers o join public.discord_messages m on m.id=o.message_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'true');
perform pg_temp.tick('94000000-0000-4000-8000-000000000001');
perform pg_temp.p('running the timer again changes nothing', $$select count(*)::text from public.waitlist_offers where session_id='94000000-0000-4000-8000-000000000001'$$, '1');

-- ---- who may do what -------------------------------------------------------------
perform pg_temp.t('p2 reads own offer', '00000000-0000-4000-8000-0000000009a2', $$select count(*)::text from public.waitlist_offers$$, '1');
perform pg_temp.t('p3 can''t read p2''s offer', '00000000-0000-4000-8000-0000000009a3', $$select count(*)::text from public.waitlist_offers$$, '0');
perform pg_temp.t('anon can''t read offers', 'anon', $$select count(*)::text from public.waitlist_offers$$, 'ERR: permission denied%');
perform pg_temp.t('p2 can''t extend the offer', '00000000-0000-4000-8000-0000000009a2', $$update public.waitlist_offers set expires_at = now() + interval '9 days' returning id::text$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t run the internals', '00000000-0000-4000-8000-0000000009a2', $$select private.advance_waitlist('94000000-0000-4000-8000-000000000001')::text$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t change the settings', '00000000-0000-4000-8000-0000000009a2', $$update public.waitlist_settings set offer_minutes = 600 returning id::text$$, '<null>');
perform pg_temp.t('p1 (not waiting) claims -> SEAT_HELD', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'ERR: SEAT_HELD');
perform pg_temp.t('p3 (second in line) claims -> SEAT_HELD', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000003')$$, 'ERR: SEAT_HELD');
perform pg_temp.t('p1 can wait instead', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'waitlist');
perform pg_temp.t('p1 leaves again', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');

-- ---- no answer, declining, skipping ----------------------------------------------
update public.waitlist_offers set expires_at = now() - interval '1 second' where session_id='94000000-0000-4000-8000-000000000001' and outcome='open';
perform pg_temp.t('p2 is late and p3 is next -> OFFER_EXPIRED', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000002')$$, 'ERR: OFFER_EXPIRED');
perform pg_temp.tick('94000000-0000-4000-8000-000000000001');
perform pg_temp.p('the seat moved to p3', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF3');
perform pg_temp.t('p2 is at the bottom', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '94000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:OF3,2:OF4,3:OF2');
perform pg_temp.p('p2''s unsent message is dropped', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind='waitlist_offer'$$, '1/0');
update public.characters set active = false where id='93000000-0000-4000-8000-000000000004';
perform pg_temp.t('p3 declines', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p3 is recorded as declined', $$select outcome from public.waitlist_offers o join public.signups su on su.id=o.signup_id where su.character_id='93000000-0000-4000-8000-000000000003' and o.session_id='94000000-0000-4000-8000-000000000001' order by (o.outcome='open') desc, o.closed_at desc, o.id limit 1$$, 'declined');
perform pg_temp.p('p4 (inactive character) is skipped, p2 is offered', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF2');
perform pg_temp.t('p4 keeps the place', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '94000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:OF4,2:OF2');
update public.waitlist_offers set expires_at = now() - interval '1 second' where session_id='94000000-0000-4000-8000-000000000001' and outcome='open';
perform pg_temp.tick('94000000-0000-4000-8000-000000000001');
perform pg_temp.p('only p2 can take it: offered again (cycling)', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF2');
update public.waitlist_offers set expires_at = now() - interval '1 second' where session_id='94000000-0000-4000-8000-000000000001' and outcome='open';
perform pg_temp.t('sole eligible player, seconds late, still gets it', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000002')$$, 'confirmed');
perform pg_temp.p('offer recorded as accepted', $$select count(*)::text from public.waitlist_offers o join public.signups su on su.id=o.signup_id where su.character_id='93000000-0000-4000-8000-000000000002' and o.outcome='accepted'$$, '1');
perform pg_temp.p('no message left waiting for p2', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind='waitlist_offer'$$, '4/0');
update public.characters set active = true where id='93000000-0000-4000-8000-000000000004';

-- ---- the DM changes the session --------------------------------------------------
perform pg_temp.t('p1 waits behind p4 (so p4 isn''t the only one)', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'waitlist');
update public.sessions set seat_cap = 2 where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('raising the cap offers the new seat to p4', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF4');
update public.sessions set seat_cap = 1 where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('lowering it withdraws the offer', $$select outcome from public.waitlist_offers o join public.signups su on su.id=o.signup_id where su.character_id='93000000-0000-4000-8000-000000000004' and o.session_id='94000000-0000-4000-8000-000000000001' order by (o.outcome='open') desc, o.closed_at desc, o.id limit 1$$, 'closed');
perform pg_temp.p('...and tells p4', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind='waitlist_withdrawn'$$, '1/1');
perform pg_temp.t('p4 keeps the place', 'anon', $$select coalesce(string_agg(waitlist_position||':'||character_name, ',' order by waitlist_position),'none') from public.session_roster where session_id = '94000000-0000-4000-8000-000000000001' and status = 'waitlist'$$, '1:OF4,2:OF1');
update public.sessions set seat_cap = 2 where id='94000000-0000-4000-8000-000000000001';
update public.sessions set starts_at = now() + interval '100 minutes', ends_at = now() + interval '5 hours' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('moving the game earlier shortens the offer to the cutoff', $$select extract(epoch from expires_at - now())::int::text from public.waitlist_offers where session_id='94000000-0000-4000-8000-000000000001' and outcome='open'$$, '2400');

-- ---- after the cutoff ------------------------------------------------------------
update public.sessions set starts_at = now() + interval '50 minutes' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('no open offers', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'none');
perform pg_temp.p('p4 is told the seat is open', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind='waitlist_open_seat'$$, '1/1');
perform pg_temp.tick('94000000-0000-4000-8000-000000000001');
perform pg_temp.p('told once per seat', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind='waitlist_open_seat'$$, '1/1');
update public.sessions set starts_at = now() + interval '65 minutes' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('5 minutes before the cutoff: too late for an offer', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'none');
update public.sessions set starts_at = now() + interval '66 minutes' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.p('6 minutes before the cutoff: still offered (p4 let one run out, so p1 is next)', $$select coalesce(string_agg(ch.name, ',' order by ch.name),'none') from public.waitlist_offers o join public.signups su on su.id=o.signup_id join public.characters ch on ch.id=su.character_id where o.session_id='94000000-0000-4000-8000-000000000001' and o.outcome='open'$$, 'OF1');
update public.sessions set starts_at = now() + interval '50 minutes' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.t('board: the seat is open', 'anon', $$select seats_taken||'/'||seats_held||'/'||seats_left from public.session_board where id='94000000-0000-4000-8000-000000000001'$$, '1/0/1');
perform pg_temp.t('p3 (not waiting) can take it', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000003')$$, 'confirmed');
perform pg_temp.t('p3 cancels', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p4 is told again (the message that hadn''t gone out was dropped)', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind='waitlist_open_seat'$$, '3/2');
perform pg_temp.t('p4 takes it', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000004')$$, 'confirmed');
perform pg_temp.t('p1 leaves', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');

-- ---- switching and cancelling ----------------------------------------------------
update public.sessions set starts_at = '2031-09-07 17:00 America/Chicago', ends_at = '2031-09-07 21:00 America/Chicago' where id='94000000-0000-4000-8000-000000000001';
perform pg_temp.t('p1 takes O2', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000002','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
update public.profiles set waitlist_auto_seat = true where id = '00000000-0000-4000-8000-0000000009a1';
perform pg_temp.t('p1 waits for O1', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'waitlist');
perform pg_temp.t('p3 waits for O2', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000002','93000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p4 cancels O1', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000001' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('only p1 waits, but holds O2: an offer that names it, not a seat', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a1' and kind like 'waitlist_offer' and body like '%already have a seat in "ZZ O2" at that time%you stay in "ZZ O2" and this seat opens to anyone.%'$$, '1/1');
perform pg_temp.p('p1 is still waiting', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a1' and su.session_id='94000000-0000-4000-8000-000000000001' and su.status<>'cancelled'$$, 'waitlist/open');
perform pg_temp.t('p4 waits for O2, behind p3', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000002','93000000-0000-4000-8000-000000000004')$$, 'waitlist');
perform pg_temp.t('p1 has the offer but holds O2 -> OVERLAPPING_SEAT', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'ERR: OVERLAPPING_SEAT');
perform pg_temp.t('p1 switches O2 -> O1', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000002' and status <> 'cancelled'),'94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.p('p3 is offered the O2 seat', $$select count(*)::text from public.waitlist_offers o join public.signups su on su.id=o.signup_id where o.session_id='94000000-0000-4000-8000-000000000002' and o.outcome='open' and su.player_id='00000000-0000-4000-8000-0000000009a3'$$, '1');
update public.sessions set status = 'cancelled' where id='94000000-0000-4000-8000-000000000002';
perform pg_temp.p('cancelling the session closes the offer', $$select outcome from public.waitlist_offers where session_id='94000000-0000-4000-8000-000000000002'$$, 'closed');
perform pg_temp.p('...and drops its unsent message', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a3' and kind='waitlist_offer' and body like '%ZZ O2%'$$, '1/0');

-- ---- automatic seating, and the only person waiting -------------------------------
update public.profiles set waitlist_auto_seat = true where id = '00000000-0000-4000-8000-0000000009a2';
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('94000000-0000-4000-8000-000000000003','92000000-0000-4000-8000-00000000000a','ZZ O3','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002','2031-09-14 17:00 America/Chicago','2031-09-14 21:00 America/Chicago',1,'published','2025-01-01','2025-01-01');
perform pg_temp.t('p1 takes O3', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 waits, alone', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000002')$$, 'waitlist');
perform pg_temp.t('p1 cancels O3', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p2 is seated without asking', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a2' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'confirmed/seated');
perform pg_temp.p('...and told, with how to cancel', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind like 'waitlist_seated' and body like '%You have a seat in "ZZ O3" (Sun, Sep 14, 5:00 PM)%seated automatically%cancel%'$$, '1/1');
perform pg_temp.t('board: 1 taken, 0 held', 'anon', $$select seats_taken||'/'||seats_held||'/'||seats_left from public.session_board where id='94000000-0000-4000-8000-000000000003'$$, '1/0/0');
perform pg_temp.t('p2 cancels', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('the unsent message is dropped', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind like 'waitlist_seated' and body like '%ZZ O3%'$$, '1/0');
perform pg_temp.t('p1 takes O3 again', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 waits again', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000002')$$, 'waitlist');
update public.characters set active = false where id='93000000-0000-4000-8000-000000000002';
perform pg_temp.t('p1 cancels while p2''s character is inactive', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('nobody is seated', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a2' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/none');
update public.characters set active = true where id='93000000-0000-4000-8000-000000000002';
perform pg_temp.t('p2 claims the free seat before the timer runs', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000002')$$, 'confirmed');
perform pg_temp.p('no message for a seat p2 just took', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind like 'waitlist_%' and body like '%ZZ O3%'$$, '2/0');
perform pg_temp.t('p3 waits for O3', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p4 waits for O3', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000004')$$, 'waitlist');
perform pg_temp.t('p2 cancels O3', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('two waiting: p3 gets an offer', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/open');
update public.waitlist_offers set expires_at = now() - interval '1 second', offered_at = offered_at - interval '1 minute' where session_id='94000000-0000-4000-8000-000000000003' and outcome='open';
perform pg_temp.tick('94000000-0000-4000-8000-000000000003');
perform pg_temp.t('p4 turns it down, leaving p3 alone', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p3 ignored an offer and is now alone: not seated, not offered again', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/expired');
perform pg_temp.t('...the seat is open to anyone', 'anon', $$select seats_taken||'/'||seats_held||'/'||seats_left from public.session_board where id='94000000-0000-4000-8000-000000000003'$$, '0/0/1');
perform pg_temp.tick('94000000-0000-4000-8000-000000000003');
perform pg_temp.p('the timer changes nothing', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/expired');
update public.sessions set starts_at = now() + interval '50 minutes', ends_at = now() + interval '4 hours' where id='94000000-0000-4000-8000-000000000003';
perform pg_temp.p('no notice to p3 after the cutoff either', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a3' and kind like 'waitlist_open_seat' and body like '%ZZ O3%'$$, '0/0');
update public.sessions set starts_at = '2031-09-14 17:00 America/Chicago', ends_at = '2031-09-14 21:00 America/Chicago' where id='94000000-0000-4000-8000-000000000003';
update public.waitlist_offers set closed_at = closed_at - interval '1 minute' where session_id='94000000-0000-4000-8000-000000000003' and outcome='expired';
perform pg_temp.t('p1, not waiting, takes the open seat', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
update public.profiles set waitlist_auto_seat = true where id = '00000000-0000-4000-8000-0000000009a3';
perform pg_temp.t('p1 cancels: a new opening', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p3, who turned the setting on, is seated this time', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'confirmed/seated');
perform pg_temp.t('p3 cancels', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.t('p1 is back in O3', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p3 waits for O3 again', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p4 waits behind p3', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000004')$$, 'waitlist');
perform pg_temp.t('p1 cancels once more', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p3 is seated although p4 is waiting too', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'confirmed/seated');
perform pg_temp.p('p4 keeps waiting', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a4' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/none');
update public.profiles set waitlist_auto_seat = false where id = '00000000-0000-4000-8000-0000000009a3';
perform pg_temp.t('p3 cancels again', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p4 (setting off) gets an offer', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a4' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/open');
update public.profiles set waitlist_auto_seat = true where id = '00000000-0000-4000-8000-0000000009a4';
perform pg_temp.tick('94000000-0000-4000-8000-000000000003');
perform pg_temp.p('p4 turns it on while holding the offer: seated', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a4' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'confirmed/seated');
perform pg_temp.p('...the unsent offer is dropped', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind like 'waitlist_offer' and body like '%ZZ O3%'$$, '2/0');
update public.profiles set waitlist_auto_seat = false where id = '00000000-0000-4000-8000-0000000009a4';
perform pg_temp.t('p4 cancels', '00000000-0000-4000-8000-0000000009a4', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
-- The two profile settings.
perform pg_temp.t('p2 turns automatic seating off', '00000000-0000-4000-8000-0000000009a2', $$update public.profiles set waitlist_auto_seat = false where id = auth.uid() returning waitlist_auto_seat::text$$, 'false');
perform pg_temp.t('p2 can''t change p3''s setting', '00000000-0000-4000-8000-0000000009a2', $$update public.profiles set waitlist_auto_seat = false where id = '00000000-0000-4000-8000-0000000009a3' returning 'changed'$$, '<null>');
perform pg_temp.t('p1 takes O3 yet again', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 waits, alone, with the setting off', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000002')$$, 'waitlist');
perform pg_temp.t('p1 leaves O3', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('p2 gets an offer', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a2' and su.session_id='94000000-0000-4000-8000-000000000003' and su.status<>'cancelled'$$, 'waitlist/open');
perform pg_temp.p('...that says what happens if they don''t answer', $$select count(*)||'/'||count(*) filter (where state='pending') from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a2' and kind like 'waitlist_offer' and body like '%ZZ O3%If you don''t answer by then, the seat opens to anyone.%'$$, '2/1');
perform pg_temp.t('p2 leaves O3', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000003' and status <> 'cancelled'))$$, 'cancelled');
update public.profiles set waitlist_auto_seat = true where id = '00000000-0000-4000-8000-0000000009a2';
-- Game day. This venue's clock shows about noon whenever the test runs.
insert into public.venues(id, name, timezone)
  select '90000000-0000-4000-8000-000000000002', 'ZZ Noon Venue', 'Etc/GMT' || case when h >= 0 then '+' else '' end || h
  from (select extract(hour from now() at time zone 'UTC')::int - 12 as h) x;
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-000000000003','90000000-0000-4000-8000-000000000002','ZZ T3');
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 ('94000000-0000-4000-8000-000000000004','92000000-0000-4000-8000-00000000000a','ZZ O4','90000000-0000-4000-8000-000000000002','91000000-0000-4000-8000-000000000003',now()+interval '4 hours',now()+interval '8 hours',1,'published','2025-01-01','2025-01-01');
perform pg_temp.t('p1 takes O4, today', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('p2 waits for O4, alone', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000002')$$, 'waitlist');
perform pg_temp.t('p1 cancels O4', '00000000-0000-4000-8000-0000000009a1', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000004' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('game day: p2, with the setting on, is seated', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a2' and su.session_id='94000000-0000-4000-8000-000000000004' and su.status<>'cancelled'$$, 'confirmed/seated');
perform pg_temp.t('p3 (setting off) waits for O4', '00000000-0000-4000-8000-0000000009a3', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000003')$$, 'waitlist');
perform pg_temp.t('p2 cancels O4', '00000000-0000-4000-8000-0000000009a2', $$select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '94000000-0000-4000-8000-000000000004' and status <> 'cancelled'))$$, 'cancelled');
perform pg_temp.p('game day: p3 gets an offer', $$select su.status||'/'||coalesce((select o.outcome from public.waitlist_offers o where o.signup_id=su.id order by (o.outcome='open') desc, (o.outcome='seated') desc limit 1),'none') from public.signups su where su.player_id='00000000-0000-4000-8000-0000000009a3' and su.session_id='94000000-0000-4000-8000-000000000004' and su.status<>'cancelled'$$, 'waitlist/open');
perform pg_temp.p('...for one hour', $$select extract(epoch from expires_at-now())::int::text from public.waitlist_offers where session_id='94000000-0000-4000-8000-000000000004' and outcome='open'$$, '3600');
-- Night. This venue's clock shows about 3 AM whenever the test runs.
insert into public.venues(id, name, timezone)
  select '90000000-0000-4000-8000-000000000003', 'ZZ Night Venue', 'Etc/GMT' || case when h >= 0 then '+' else '' end || h
  from (select case when u < 15 then u - 3 else u - 27 end as h
        from (select extract(hour from now() at time zone 'UTC')::int as u) y) x;
perform private.queue_waitlist_message('00000000-0000-4000-8000-0000000009a3', 'waitlist_test', 'x', now() + interval '2 days', (select timezone from public.venues where id='90000000-0000-4000-8000-000000000003'));
perform pg_temp.p('at night a message waits', $$select (next_attempt_at > now())::text from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a3' and kind='waitlist_test'$$, 'true');
update public.profiles set waitlist_overnight = true where id = '00000000-0000-4000-8000-0000000009a4';
perform private.queue_waitlist_message('00000000-0000-4000-8000-0000000009a4', 'waitlist_test', 'x', now() + interval '2 days', (select timezone from public.venues where id='90000000-0000-4000-8000-000000000003'));
perform pg_temp.p('...but not for someone who wants them at night', $$select (next_attempt_at > now())::text from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a4' and kind='waitlist_test'$$, 'false');
perform private.queue_waitlist_message('00000000-0000-4000-8000-0000000009a3', 'waitlist_early', 'x', now() + interval '2 days', (select timezone from public.venues where id='90000000-0000-4000-8000-000000000003'), now() + interval '2 hours');
perform pg_temp.p('...or when 9 AM is too late for the game', $$select (next_attempt_at > now())::text from public.discord_messages where profile_id='00000000-0000-4000-8000-0000000009a3' and kind='waitlist_early'$$, 'false');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

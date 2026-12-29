-- Messages (signup notes) test for a hosted Supabase project (dev only, never prod).
-- Same shape as signup_test.sql: one DO block that creates fake users and
-- data, runs each case as a given user, then RAISES on purpose so the whole
-- block rolls back. Nothing is left behind.
-- The "error" you get back starts with TEST_RESULTS and holds a JSON array:
-- every entry should have "ok": true.
-- Needs migrations up to 20261228220000_cancel_signup_note.
--
-- Cast (ids end in ...9aN):
--   A  admin                      D1 dm, staff of the campaign
--   D2 dm of nothing here         F  dm, fill-in DM of session S1 (not staff)
--   P, Q  players
do $do$
declare v_note uuid;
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
 ('00000000-0000-4000-8000-0000000009a1','zz-no-admin@example.invalid','{"full_name":"zz_no_admin","provider_id":"951","custom_claims":{"global_name":"ZZ Admin"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a2','zz-no-d1@example.invalid','{"full_name":"zz_no_d1","provider_id":"952","custom_claims":{"global_name":"ZZ DM One"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a3','zz-no-d2@example.invalid','{"full_name":"zz_no_d2","provider_id":"953","custom_claims":{"global_name":"ZZ DM Two"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a4','zz-no-f@example.invalid','{"full_name":"zz_no_f","provider_id":"954","custom_claims":{"global_name":"ZZ Fill-in"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a5','zz-no-p@example.invalid','{"full_name":"zz_no_p","provider_id":"955","custom_claims":{"global_name":"ZZ Pat"}}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009a6','zz-no-q@example.invalid','{"full_name":"zz_no_q","provider_id":"956","custom_claims":{"global_name":"ZZ Quinn"}}','{"provider":"discord"}');
update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000009a1';
update public.profiles set role = 'dm' where id in ('00000000-0000-4000-8000-0000000009a2','00000000-0000-4000-8000-0000000009a3','00000000-0000-4000-8000-0000000009a4');
insert into public.venues(id, name, timezone) values ('90000000-0000-4000-8000-000000000001', 'ZZ Notes Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-000000000001', '90000000-0000-4000-8000-000000000001', 'ZZ NT1');
insert into public.campaigns(id, name, type_id)
  select '92000000-0000-4000-8000-000000000001', 'ZZ Notes Campaign', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values ('92000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000009a2');
insert into public.characters(id, owner_id, name, campaign_id) values
 ('93000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000009a5', 'ZZ P hero', '92000000-0000-4000-8000-000000000001'),
 ('93000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000009a6', 'ZZ Q hero', '92000000-0000-4000-8000-000000000001');
-- S1: one seat, fill-in DM F. S2: another day, no DM named.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status) values
 ('94000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001','ZZ NS1','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a4','2031-08-03 17:00 America/Chicago','2031-08-03 21:00 America/Chicago',1,'published'),
 ('94000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-000000000001','ZZ NS2','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',null,'2031-08-10 17:00 America/Chicago','2031-08-10 21:00 America/Chicago',4,'published');
update public.sessions set general_open_at = now() - interval '1 day', priority_open_at = null where id in ('94000000-0000-4000-8000-000000000001','94000000-0000-4000-8000-000000000002');

-- ---- sending ------------------------------------------------------------------
perform pg_temp.t('P signs up for S1 with a note', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000001','  zz-p1  ')$$, 'confirmed');
perform pg_temp.t('Q joins the S1 waitlist with a note', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.join_waitlist('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000002','zz-q1')$$, 'waitlist');
perform pg_temp.t('Q signs up for S2 without a note', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000002','93000000-0000-4000-8000-000000000002')$$, 'confirmed');
-- ---- who reads what -------------------------------------------------------------
perform pg_temp.t('campaign DM reads both notes', '00000000-0000-4000-8000-0000000009a2', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1');
perform pg_temp.t('fill-in DM of S1 reads both notes', '00000000-0000-4000-8000-0000000009a4', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1');
perform pg_temp.t('admin reads both notes', '00000000-0000-4000-8000-0000000009a1', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1');
perform pg_temp.t('DM of another campaign reads none', '00000000-0000-4000-8000-0000000009a3', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'none');
perform pg_temp.t('the player who wrote one reads none', '00000000-0000-4000-8000-0000000009a5', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'none');
perform pg_temp.t('DM of another campaign counts none', '00000000-0000-4000-8000-0000000009a3', $$select total || '/' || unread from public.count_signup_notes()$$, '0/0');
perform pg_temp.t('player counts none', '00000000-0000-4000-8000-0000000009a5', $$select total || '/' || unread from public.count_signup_notes()$$, '0/0');
perform pg_temp.t('entry shows player, character, session, status, unread', '00000000-0000-4000-8000-0000000009a2', $$select concat_ws('|', player_name, character_name, session_title, venue_timezone, signup_status, unread) from public.list_signup_notes() where body = 'zz-q1'$$, 'ZZ Quinn|ZZ Q hero|ZZ NS1|America/Chicago|waitlist|t');
perform pg_temp.t('no direct read of the notes table', '00000000-0000-4000-8000-0000000009a2', $$select count(*)::text from public.signup_notes$$, 'ERR: permission denied%');
perform pg_temp.t('no direct read of the status table', '00000000-0000-4000-8000-0000000009a2', $$select count(*)::text from public.signup_note_status$$, 'ERR: permission denied%');
perform pg_temp.t('anon cannot list', 'anon', $$select count(*)::text from public.list_signup_notes()$$, 'ERR: permission denied%');
perform pg_temp.t('anon cannot count', 'anon', $$select count(*)::text from public.count_signup_notes()$$, 'ERR: permission denied%');
-- ---- unread ----------------------------------------------------------------------
perform pg_temp.t('D1 counts 2, both unread', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '2/2');
perform pg_temp.t('D1 reads one', '00000000-0000-4000-8000-0000000009a2', $$select public.mark_signup_notes_read(array[(select id from public.list_signup_notes(false) where body = 'zz-p1')])::text$$, '<null>');
perform pg_temp.t('D1 counts 2, one unread', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '2/1');
perform pg_temp.t('F still has both unread', '00000000-0000-4000-8000-0000000009a4', $$select total || '/' || unread from public.count_signup_notes()$$, '2/2');
perform pg_temp.t('marking read twice is harmless', '00000000-0000-4000-8000-0000000009a2', $$select public.mark_signup_notes_read(array[(select id from public.list_signup_notes(false) where body = 'zz-p1')])::text$$, '<null>');
select id into v_note from public.signup_notes where body = 'zz-p1';
perform pg_temp.t('P marks a note it cannot read: skipped', '00000000-0000-4000-8000-0000000009a5', format($$select public.mark_signup_notes_read(array[%L]::uuid[])::text$$, v_note), '<null>');
insert into r(name, expect, got, ok) select 'no status row for P', '0', count(*)::text, count(*) = 0 from public.signup_note_status where profile_id = '00000000-0000-4000-8000-0000000009a5';
-- ---- archive (personal) -------------------------------------------------------------
perform pg_temp.t('D1 archives the unread one', '00000000-0000-4000-8000-0000000009a2', $$select public.archive_signup_note((select id from public.list_signup_notes(false) where body = 'zz-q1'), true)::text$$, '');
perform pg_temp.t('gone from D1 main list', '00000000-0000-4000-8000-0000000009a2', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1');
perform pg_temp.t('in D1 archive', '00000000-0000-4000-8000-0000000009a2', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(true) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-q1');
perform pg_temp.t('D1 counts 1, none unread', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '1/0');
perform pg_temp.t('F keeps both in the main list', '00000000-0000-4000-8000-0000000009a4', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1');
perform pg_temp.t('F archive is empty', '00000000-0000-4000-8000-0000000009a4', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(true) where campaign_name = 'ZZ Notes Campaign'$$, 'none');
perform pg_temp.t('admin keeps both in the main list', '00000000-0000-4000-8000-0000000009a1', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1');
perform pg_temp.t('D2 cannot archive it', '00000000-0000-4000-8000-0000000009a3', format($$select public.archive_signup_note(%L, true)::text$$, v_note), 'ERR: NOTE_NOT_FOUND');
perform pg_temp.t('P cannot archive it', '00000000-0000-4000-8000-0000000009a5', format($$select public.archive_signup_note(%L, true)::text$$, v_note), 'ERR: NOTE_NOT_FOUND');
perform pg_temp.t('anon cannot archive', 'anon', format($$select public.archive_signup_note(%L, true)::text$$, v_note), 'ERR: permission denied%');
perform pg_temp.t('D1 moves it back', '00000000-0000-4000-8000-0000000009a2', $$select public.archive_signup_note((select id from public.list_signup_notes(true) where body = 'zz-q1'), false)::text$$, '');
perform pg_temp.t('back in D1 main list, still read', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '2/0');
-- ---- cancelled, replaced and repeated notes -------------------------------------------
perform pg_temp.t('P cancels S1', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.cancel_signup((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000001' and player_id = auth.uid()))$$, 'cancelled');
perform pg_temp.t('the note stays, marked cancelled', '00000000-0000-4000-8000-0000000009a2', $$select signup_status::text from public.list_signup_notes() where body = 'zz-p1'$$, 'cancelled');
-- Q takes the seat with a second note: both are kept.
perform pg_temp.t('Q gives up S2', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.cancel_signup((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000002' and player_id = auth.uid()))$$, 'cancelled');
perform pg_temp.t('Q takes the S1 seat with a new note', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000002','zz-q2')$$, 'confirmed');
perform pg_temp.t('D1 has all three notes', '00000000-0000-4000-8000-0000000009a2', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'zz-p1,zz-q1,zz-q2');
perform pg_temp.t('only the new one is unread', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '3/1');
-- ---- switching: a note to each DM --------------------------------------------------
-- S3 (DM F) and S4 (DM D2) are at the same time; S5 too, but full.
insert into public.game_tables(id, venue_id, name) values
 ('91000000-0000-4000-8000-000000000002', '90000000-0000-4000-8000-000000000001', 'ZZ NT2'),
 ('91000000-0000-4000-8000-000000000003', '90000000-0000-4000-8000-000000000001', 'ZZ NT3');
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status) values
 ('94000000-0000-4000-8000-000000000003','92000000-0000-4000-8000-000000000001','ZZ NS3','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000009a4','2031-08-17 17:00 America/Chicago','2031-08-17 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000004','92000000-0000-4000-8000-000000000001','ZZ NS4','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000009a3','2031-08-17 17:00 America/Chicago','2031-08-17 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-000000000005','92000000-0000-4000-8000-000000000001','ZZ NS5','90000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000003',null,'2031-08-17 17:00 America/Chicago','2031-08-17 21:00 America/Chicago',1,'published');
update public.sessions set general_open_at = now() - interval '1 day', priority_open_at = null where id in ('94000000-0000-4000-8000-000000000003','94000000-0000-4000-8000-000000000004','94000000-0000-4000-8000-000000000005');
perform pg_temp.t('P signs up for S3', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('Q fills S5', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000005','93000000-0000-4000-8000-000000000002')$$, 'confirmed');
perform pg_temp.t('a refused switch', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.switch_seat_with_notes((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed'),'94000000-0000-4000-8000-000000000005','93000000-0000-4000-8000-000000000001','zz-s-x','zz-s-y')$$, 'ERR: SESSION_FULL');
perform pg_temp.t('saves no note', '00000000-0000-4000-8000-0000000009a1', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-s%'$$, 'none');
perform pg_temp.t('someone else cannot use P seat', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.switch_seat_with_notes((select signup_id from public.session_roster where session_id = '94000000-0000-4000-8000-000000000003'),'94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000002',null,'zz-s-z')$$, 'ERR: SWITCH_FROM_INVALID');
perform pg_temp.t('anon cannot switch', 'anon', $$select status::text from public.switch_seat_with_notes(gen_random_uuid(),'94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000001')$$, 'ERR: permission denied%');
perform pg_temp.t('P switches S3 to S4 with both notes', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.switch_seat_with_notes((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed'),'94000000-0000-4000-8000-000000000004','93000000-0000-4000-8000-000000000001','zz-s-join','  zz-s-leave ')$$, 'confirmed');
perform pg_temp.t('the DM they left reads only the leaving note', '00000000-0000-4000-8000-0000000009a4', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-s%'$$, 'zz-s-leave:cancelled');
perform pg_temp.t('the DM they joined reads only the joining note', '00000000-0000-4000-8000-0000000009a3', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-s%'$$, 'zz-s-join:confirmed');
perform pg_temp.t('P switches back without notes', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.switch_seat_with_notes((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000004' and player_id = auth.uid() and status = 'confirmed'),'94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001',null,'  ')$$, 'confirmed');
perform pg_temp.t('no note added', '00000000-0000-4000-8000-0000000009a1', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-s%'$$, 'zz-s-join:cancelled,zz-s-leave:cancelled');
-- ---- cancelling: a note to the DM ---------------------------------------------------
-- P holds S3 (DM F).
perform pg_temp.t('someone else cannot cancel P seat', '00000000-0000-4000-8000-0000000009a6', $$select status::text from public.cancel_signup_with_note((select signup_id from public.session_roster where session_id = '94000000-0000-4000-8000-000000000003'),'zz-c-x')$$, 'ERR: SIGNUP_NOT_FOUND');
perform pg_temp.t('anon cannot cancel', 'anon', $$select status::text from public.cancel_signup_with_note(gen_random_uuid(),'zz-c-x')$$, 'ERR: permission denied%');
perform pg_temp.t('a note that is too long is refused', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.cancel_signup_with_note((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed'),repeat('x', 1001))$$, 'ERR: %check constraint%');
perform pg_temp.t('and the seat is kept', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.signups where id = (select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed')$$, 'confirmed');
perform pg_temp.t('P cancels S3 with a note', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.cancel_signup_with_note((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed'),'  zz-c-bye ')$$, 'cancelled');
perform pg_temp.t('the DM reads it, marked cancelled', '00000000-0000-4000-8000-0000000009a4', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-c%'$$, 'zz-c-bye:cancelled');
perform pg_temp.t('a DM of another session does not', '00000000-0000-4000-8000-0000000009a3', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-c%'$$, 'none');
perform pg_temp.t('cancelling twice is refused', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.cancel_signup_with_note((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() order by cancelled_at desc limit 1),'zz-c-again')$$, 'ERR: ALREADY_CANCELLED');
perform pg_temp.t('P signs up for S3 again', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.claim_seat('94000000-0000-4000-8000-000000000003','93000000-0000-4000-8000-000000000001')$$, 'confirmed');
perform pg_temp.t('and cancels with an empty note', '00000000-0000-4000-8000-0000000009a5', $$select status::text from public.cancel_signup_with_note((select id from public.signups where session_id = '94000000-0000-4000-8000-000000000003' and player_id = auth.uid() and status = 'confirmed'),'  ')$$, 'cancelled');
perform pg_temp.t('only the first note was saved', '00000000-0000-4000-8000-0000000009a1', $$select coalesce(string_agg(body || ':' || signup_status, ',' order by body), 'none') from public.list_signup_notes() where body like 'zz-c%'$$, 'zz-c-bye:cancelled');
-- ---- losing the role ---------------------------------------------------------------
update public.profiles set role = 'player' where id = '00000000-0000-4000-8000-0000000009a2';
perform pg_temp.t('a former DM reads none', '00000000-0000-4000-8000-0000000009a2', $$select coalesce(string_agg(body, ',' order by body), 'none') from public.list_signup_notes(false) where campaign_name = 'ZZ Notes Campaign'$$, 'none');
perform pg_temp.t('a former DM counts none', '00000000-0000-4000-8000-0000000009a2', $$select total || '/' || unread from public.count_signup_notes()$$, '0/0');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

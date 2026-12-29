-- Lowering a seat cap below the signups: test for a hosted Supabase project (dev only).
-- Same shape as early_signup_test.sql: everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261228230000_lower_cap_cutoff.
-- Cast: 1 the DM; 2 and 3 regulars (came 3 of 4 days); 4 to 8 not; 9 a DM elsewhere.
-- Session c1, six seats. Seats taken in the order 4, 5, 2, 6, 7, 3; 8 waits.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009d';  -- + 1..9: accounts
  h text := '93000000-0000-4000-8000-0000000000d';  -- + 2..8: their characters
  g1 text := '96000000-0000-4000-8000-0000000000d'; -- + 2..8: their signups
  ca uuid := '92000000-0000-4000-8000-0000000000d1';
  ve uuid := '90000000-0000-4000-8000-0000000000d1';
  c1 uuid := '94000000-0000-4000-8000-0000000000d1';
  prev text; low text; line text; seats text; msgs text;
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
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-lc'||g||'@example.invalid', jsonb_build_object('full_name','zz_lc_'||g,'provider_id','971'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,9) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||9)::uuid);
insert into public.venues(id, name, timezone) values (ve, 'ZZ Cap Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-0000000000d1', ve, 'ZZ T1');
insert into public.campaigns(id, name, type_id) select ca, 'ZZ Cap', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (ca, (u||1)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ZZ LC '||g, ca from generate_series(2,8) g;
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-0000000000d'||g)::uuid, ca, date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('95000000-0000-4000-8000-0000000000d'||x.d)::uuid, (u||x.p)::uuid, true
  from (values (1,2),(2,2),(3,2), (2,3),(3,3),(4,3), (1,4),(2,4)) x(d,p);
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  values (c1, ca, 'ZZ cap', ve, '91000000-0000-4000-8000-0000000000d1', now() + interval '9 days', now() + interval '9 days 3 hours',
          6, 'published', now() - interval '2 days', now() - interval '1 day');
insert into public.signups(id, session_id, player_id, character_id, status, confirmed_at, created_at)
  select (g1||x.p)::uuid, c1, (u||x.p)::uuid, (h||x.p)::uuid, 'confirmed', now() - x.ago * interval '1 minute', now() - x.ago * interval '1 minute'
  from (values (4,60),(5,50),(2,40),(6,30),(7,20),(3,10)) x(p,ago);
insert into public.signups(id, session_id, player_id, character_id, status, waitlist_rank)
  values ((g1||8)::uuid, c1, (u||8)::uuid, (h||8)::uuid, 'waitlist', 1);
update public.profiles set notify_seats = false where id = (u||7)::uuid;

prev  := 'select coalesce(string_agg(right(signup_id::text,1)||''=''||place||'' ''||character_name, '', '' order by place), ''nobody'') from public.preview_lower_seat_cap('''||c1||''', %s)';
low   := 'select public.lower_seat_cap('''||c1||''', %s, array[%s]::uuid[])::text';
seats := 'select s.seat_cap||'': ''||string_agg(right(su.player_id::text,1), '''' order by su.player_id) from public.sessions s join public.signups su on su.session_id = s.id and su.status = ''confirmed'' where s.id = '''||c1||''' group by s.seat_cap';
line  := 'select string_agg(right(signup_id::text,1), '''' order by waitlist_position) from public.session_roster where status = ''waitlist'' and session_id = '''||c1||'''';
msgs  := 'select coalesce(string_agg(right(profile_id::text,1)||'' ''||state, '', '' order by profile_id, state), ''none'') from public.discord_messages where kind = ''seat_moved'' and profile_id::text like '''||u||'%''';

-- ---- who may, and who would move
perform pg_temp.t('a plain save is still refused', u||1, 'update public.sessions set seat_cap = 5 where id = '''||c1||''' returning ''ok''', 'ERR: CAP_BELOW_CONFIRMED');
perform pg_temp.t('list: signed out', 'anon', format(prev, 5), 'ERR: permission denied%');
perform pg_temp.t('list: a player', u||4, format(prev, 5), 'ERR: NOT_ALLOWED');
perform pg_temp.t('list: a DM of another campaign', u||9, format(prev, 5), 'ERR: NOT_ALLOWED');
perform pg_temp.t('list: to 5, the latest who isn''t a regular', u||1, format(prev, 5), '7=1 ZZ LC 7');
perform pg_temp.t('list: to 3, earliest first', u||1, format(prev, 3), '5=1 ZZ LC 5, 6=2 ZZ LC 6, 7=3 ZZ LC 7');
perform pg_temp.t('list: to 1, a regular too, and first in line', u||1, format(prev, 1), '3=1 ZZ LC 3, 4=2 ZZ LC 4, 5=3 ZZ LC 5, 6=4 ZZ LC 6, 7=5 ZZ LC 7');
perform pg_temp.t('list: enough seats', u||1, format(prev, 6), 'nobody');
perform pg_temp.t('move: a player', u||4, format(low, 5, quote_literal(g1||7)), 'ERR: NOT_ALLOWED');
perform pg_temp.t('move: a DM of another campaign', u||9, format(low, 5, quote_literal(g1||7)), 'ERR: NOT_ALLOWED');
perform pg_temp.t('move: signed out', 'anon', format(low, 5, quote_literal(g1||7)), 'ERR: permission denied%');
perform pg_temp.t('move: not the list the DM saw', u||1, format(low, 5, quote_literal(g1||6)), 'ERR: MOVES_CHANGED');
perform pg_temp.t('move: no list', u||1, format(low, 5, ''), 'ERR: MOVES_CHANGED');
perform pg_temp.t('move: the cap must go down', u||1, format(low, 6, ''), 'ERR: CAP_INVALID');
perform pg_temp.t('move: to zero', u||1, format(low, 0, ''), 'ERR: CAP_INVALID');
perform pg_temp.t('nothing changed so far', 'postgres', seats, '6: 234567');
perform pg_temp.t('nobody was told anything', 'postgres', msgs, 'none');
perform pg_temp.t('app users can''t read who was told', u||1, 'select count(*)::text from private.seat_moves', 'ERR: permission denied%');

-- ---- 6 to 5: one player, whose seat messages are off
perform pg_temp.t('6 to 5', u||1, format(low, 5, quote_literal(g1||7)), '1');
perform pg_temp.t('7 lost the seat', 'postgres', seats, '5: 23456');
perform pg_temp.t('7 is ahead of who was waiting', 'postgres', line, '78');
perform pg_temp.t('told, although seat messages are off', 'postgres', msgs, '7 pending');
perform pg_temp.t('the message', 'postgres', 'select body from public.discord_messages where kind = ''seat_moved'' and profile_id = '''||u||7||'''',
  'The number of seats in "ZZ cap" (%) has been lowered from 6 to 5.'||chr(10)||'Your reservation has been moved to the waitlist. You''re now number 1 in line.'||chr(10)||'If a seat opens, you''ll be next. See your place or leave the waitlist %');
perform pg_temp.t('it doesn''t say how players were picked', 'postgres', 'select count(*)::text from public.discord_messages where kind = ''seat_moved'' and body ilike ''%regular%''', '0');
perform pg_temp.t('it goes out now, or in the morning', 'postgres', 'select (m.next_attempt_at = private.waitlist_send_time(now(), s.starts_at, ''America/Chicago''))::text from public.discord_messages m, public.sessions s where m.kind = ''seat_moved'' and m.profile_id = '''||u||7||''' and s.id = '''||c1||'''', 'true');
perform pg_temp.t('no offer was made', 'postgres', 'select count(*)::text from public.waitlist_offers where session_id = '''||c1||'''', '0');
update public.profiles set notify_seats = true where id = (u||7)::uuid;
update public.profiles set notify_seats = false where id = (u||7)::uuid;
perform pg_temp.t('switching seat messages off keeps it', 'postgres', msgs, '7 pending');

-- ---- 5 to 3, before the first message went out
perform pg_temp.t('5 to 3', u||1, format(low, 3, quote_literal(g1||5)||','||quote_literal(g1||6)), '2');
perform pg_temp.t('5 and 6 lost theirs', 'postgres', seats, '3: 234');
perform pg_temp.t('in line by who had a seat first', 'postgres', line, '5678');
perform pg_temp.t('7''s waiting message is replaced', 'postgres', msgs, '5 pending, 6 pending, 7 expired, 7 pending');
perform pg_temp.t('with the new place and the seats 7 knew', 'postgres', 'select body from public.discord_messages where kind = ''seat_moved'' and state = ''pending'' and profile_id = '''||u||7||'''',
  '%lowered from 6 to 3.%now number 3 in line.'||chr(10)||'If a seat opens, you''ll be offered it when it''s your turn. %');

-- ---- a seat opens again, and someone leaves
perform pg_temp.t('7 leaves the waitlist', u||7, 'select (public.leave_waitlist('''||g1||7||''')).status::text', 'cancelled');
perform pg_temp.t('7 is no longer told', 'postgres', msgs, '5 pending, 6 pending, 7 expired, 7 expired');
update public.discord_messages set state = 'sent', sent_at = now() where kind = 'seat_moved' and profile_id = (u||5)::uuid;
perform pg_temp.t('the DM raises the cap', u||1, 'update public.sessions set seat_cap = 4 where id = '''||c1||''' returning ''ok''', 'ok');
perform pg_temp.t('5 gets the offer', 'postgres', 'select string_agg(right(signup_id::text,1), '''') from public.waitlist_offers where outcome = ''open'' and session_id = '''||c1||'''', '5');

-- ---- lowered while a seat is held
perform pg_temp.t('4 to 2: 4 moves', u||1, format(low, 2, quote_literal(g1||4)), '1');
perform pg_temp.t('regulars kept theirs', 'postgres', seats, '2: 23');
perform pg_temp.t('4 is first in line', 'postgres', line, '4568');
perform pg_temp.t('5''s offer is withdrawn', 'postgres', 'select outcome from public.waitlist_offers where session_id = '''||c1||'''', 'closed');
perform pg_temp.t('5''s sent message isn''t repeated', 'postgres', 'select count(*)::text from public.discord_messages where kind = ''seat_moved'' and profile_id = '''||u||5||'''', '1');

-- ---- 2 to 1: only regulars left
perform pg_temp.t('2 to 1: the later regular', u||1, format(low, 1, quote_literal(g1||3)), '1');
perform pg_temp.t('first in line', 'postgres', line, '34568');

-- ---- offers after an earlier one ran out
update public.signups set status = 'cancelled', cancelled_at = now(), waitlist_rank = null
  where session_id = c1 and status = 'waitlist' and id <> (g1||3)::uuid;
insert into public.waitlist_offers(signup_id, session_id, offered_at, expires_at, outcome, closed_at)
  values ((g1||3)::uuid, c1, now() - interval '3 hours', now() - interval '2 hours', 'expired', now() - interval '2 hours');
perform pg_temp.t('the cap goes up again', u||1, 'update public.sessions set seat_cap = 2 where id = '''||c1||''' returning ''ok''', 'ok');
perform pg_temp.t('3 is offered the seat, although an old offer ran out', 'postgres', 'select count(*)::text from public.waitlist_offers where outcome = ''open'' and signup_id = '''||g1||3||'''', '1');
perform pg_temp.t('3 takes it', u||3, 'select (public.claim_seat('''||c1||''', '''||h||3||''')).status::text', 'confirmed');

-- ---- shortly before, and when it's too late
update public.sessions set starts_at = now() + interval '61 minutes', ends_at = now() + interval '4 hours' where id = c1;
perform pg_temp.t('61 minutes before', u||1, format(low, 1, quote_literal(g1||3)), '1');
perform pg_temp.t('the message says first come, first served', 'postgres', 'select body from public.discord_messages where kind = ''seat_moved'' and state = ''pending'' and profile_id = '''||u||3||'''', '%now number 1 in line.'||chr(10)||'If a seat opens, it''s first come, first served. %');
update public.sessions set seat_cap = 2 where id = c1;
update public.signups set status = 'confirmed', confirmed_at = now(), waitlist_rank = null where id = (g1||3)::uuid;
update public.sessions set starts_at = now() + interval '60 minutes' where id = c1;
perform pg_temp.t('an hour before: no list', u||1, format(prev, 1), 'ERR: CAP_TOO_LATE');
perform pg_temp.t('an hour before: nobody is moved', u||1, format(low, 1, quote_literal(g1||3)), 'ERR: CAP_TOO_LATE');
perform pg_temp.t('raising the cap still works', u||1, 'update public.sessions set seat_cap = 4 where id = '''||c1||''' returning ''ok''', 'ok');
perform pg_temp.t('and lowering it to the seats taken', u||1, 'update public.sessions set seat_cap = 2 where id = '''||c1||''' returning ''ok''', 'ok');
update public.sessions set starts_at = now() - interval '1 minute' where id = c1;
perform pg_temp.t('started: refused', u||1, format(low, 1, quote_literal(g1||3)), 'ERR: SESSION_STARTED');
update public.sessions set status = 'cancelled' where id = c1;
perform pg_temp.t('cancelled: refused', u||1, format(prev, 1), 'ERR: SESSION_NOT_OPEN');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

-- Messages to regulars and the two switches, for a hosted Supabase project
-- (dev only). Same shape as early_signup_test.sql: one DO block that creates
-- fake users and data, then RAISES on purpose so everything rolls back. Every
-- entry in TEST_RESULTS should have "ok": true.
-- It runs the timer's own function, so real sessions are looked at too; what
-- that would queue is rolled back with the rest.
-- Needs migrations up to 20261226230000_signup_messages_overnight.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009d';  -- + 1..7: accounts
  h text := '93000000-0000-4000-8000-0000000000d';
  c uuid := '92000000-0000-4000-8000-0000000000d1';
  a uuid := '94000000-0000-4000-8000-0000000000d1';  -- the session
  b uuid := '94000000-0000-4000-8000-0000000000d2';  -- another table, same time
  v uuid := '90000000-0000-4000-8000-0000000000d1';
  told text; body text; pend text;
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who <> 'postgres' then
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

-- ---- fixtures: 1 runs the campaign; 2-6 are regulars (1 too); 7 is not --------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-sm'||g||'@example.invalid', jsonb_build_object('full_name','zz_sm_'||g,'provider_id','980'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,7) g;
update public.profiles set role = 'dm' where id = (u||1)::uuid;
insert into public.venues(id, name, timezone) values (v, 'ZZ SM Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('91000000-0000-4000-8000-0000000000d1', v, 'ZZ T1'), ('91000000-0000-4000-8000-0000000000d2', v, 'ZZ T2');
insert into public.campaigns(id, name, type_id) select c, 'ZZ SM', t.id from public.campaign_types t where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (c, (u||1)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ZZ SM '||g, c from generate_series(1,7) g;
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-0000000000d'||g)::uuid, c, date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('95000000-0000-4000-8000-0000000000d'||d)::uuid, (u||p)::uuid, true
  from generate_series(1,3) d, generate_series(1,6) p;
insert into public.attendance(sheet_id, player_id, came) values ('95000000-0000-4000-8000-0000000000d4', (u||7)::uuid, true);
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
values
 (a, c, 'ZZ Main', v, '91000000-0000-4000-8000-0000000000d1', now() + interval '4 days', now() + interval '4 days 3 hours', 3, 'draft', now() + interval '1 hour', now() + interval '2 days'),
 (b, c, 'ZZ Other', v, '91000000-0000-4000-8000-0000000000d2', now() + interval '4 days', now() + interval '4 days 3 hours', 5, 'published', now() - interval '3 days', now() - interval '2 days');
insert into private.signup_notice_rounds values (b, (now() at time zone 'America/Chicago')::date + 4, true);

-- who was told, by kind; what is still going out; a body
told := 'select string_agg(right(n.profile_id::text,1), '','' order by n.profile_id) from private.signup_notices n where n.session_id = '''||a||''' and n.kind = ''signup_%s'' and n.game_date = (select (starts_at at time zone ''America/Chicago'')::date from public.sessions where id = n.session_id)';
pend := 'select string_agg(right(m.profile_id::text,1), '','' order by m.profile_id) from public.discord_messages m join private.signup_notices n on n.message_id = m.id where n.session_id = '''||a||''' and m.kind = ''signup_%s'' and m.state = ''pending''';
body := 'select m.body from public.discord_messages m join private.signup_notices n on n.message_id = m.id where n.session_id = '''||a||''' and n.profile_id = '''||u||'%s'' and m.kind = ''signup_%s'' order by m.created_at desc, m.id limit 1';

-- ---- the switches ---------------------------------------------------------------
perform pg_temp.t('both start on', 'postgres', 'select bool_and(notify_openings and notify_seats)::text from public.profiles where id::text like '''||u||'_''', 'true');
perform pg_temp.t('4 turns openings off', u||4, 'update public.profiles set notify_openings = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('not for someone else', u||4, 'update public.profiles set notify_openings = false where id = '''||u||'2'' returning ''ok''', '<null>');
perform pg_temp.t('players cannot run the sender', u||4, 'select private.send_signup_messages()::text', 'ERR: permission denied%');

-- ---- opening ----------------------------------------------------------------------
perform private.send_signup_messages();
perform pg_temp.t('a draft announces nothing', 'postgres', format(told,'opening'), '<null>');
update public.sessions set status = 'published' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('nor before the regulars'' time', 'postgres', format(told,'opening'), '<null>');
-- 5 has a seat at the other table, 6 is already in
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (b, (u||5)::uuid, (h||5)::uuid, 'confirmed', now()), (a, (u||6)::uuid, (h||6)::uuid, 'confirmed', now());
update public.sessions set priority_open_at = now() - interval '1 minute' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('regulars are told: not the DM, 4 (off), 6 (in) or 7', 'postgres', format(told,'opening'), '2,3,5');
perform pg_temp.t('what it says', 'postgres', format(body,2,'opening'), 'You can sign up now for "ZZ Main" (%), a session of ZZ SM.'||chr(10)||'No seat is held for you, so sign up to get one.'||chr(10)||'Sign up%turn these messages off%');
perform pg_temp.t('the DM is told too', 'postgres', format(told,'dm'), '1');
perform pg_temp.t('and what that says', 'postgres', format(body,1,'dm'), 'Signup is now open for your session "ZZ Main" (%).'||chr(10)||'Regulars can sign up now, and everyone else from %.'||chr(10)||'Reminder: you''re running it in _ days.%See who has signed up%');
perform pg_temp.t('no reminder yet', 'postgres', format(told,'reminder'), '<null>');
perform private.send_signup_messages();
perform pg_temp.t('once each', 'postgres', format('select count(*)::text from public.discord_messages where kind = ''signup_opening'' and profile_id::text like %L', u||'_'), '3');
perform pg_temp.t('it ends when the game starts', 'postgres', 'select bool_and(m.expires_at = s.starts_at)::text from public.discord_messages m join private.signup_notices n on n.message_id = m.id join public.sessions s on s.id = n.session_id where s.id = '''||a||'''', 'true');
perform pg_temp.t('never between 10 PM and 9 AM', 'postgres', 'select bool_and((m.next_attempt_at at time zone ''America/Chicago'')::time >= ''09:00'' and (m.next_attempt_at at time zone ''America/Chicago'')::time < ''22:00'')::text from public.discord_messages m join private.signup_notices n on n.message_id = m.id where n.session_id = '''||a||'''', 'true');
-- 3 signs up while the message is still waiting; 2 turns the messages off
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values (a, (u||3)::uuid, (h||3)::uuid, 'waitlist', 1);
perform private.send_signup_messages();
perform pg_temp.t('3 joined meanwhile: dropped', 'postgres', format(pend,'opening'), '2,5');
perform pg_temp.t('2 turns them off', u||2, 'update public.profiles set notify_openings = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('dropped too', 'postgres', format(pend,'opening'), '5');
perform pg_temp.t('2 turns them on again', u||2, 'update public.profiles set notify_openings = true where id = auth.uid() returning ''ok''', 'ok');

-- ---- reminder ------------------------------------------------------------------------
update public.sessions set general_open_at = now() - interval '1 minute', priority_open_at = now() - interval '1 day' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('reminded: 2; not 3 (waiting), 5 (other table), 6 (in)', 'postgres', format(told,'reminder'), '2');
perform pg_temp.t('with the seats left', 'postgres', format(body,2,'reminder'), 'Reminder: you haven''t signed up for "ZZ Main"%Signup is now open, and 1 seat is left.%Sign up%');
perform pg_temp.t('it replaces a first message still waiting', 'postgres', format(pend,'opening'), '5');
perform private.send_signup_messages();
perform pg_temp.t('one message to the DM', 'postgres', format('select count(*)::text from public.discord_messages where kind = ''signup_dm'' and profile_id::text like %L', u||'_'), '1');
perform pg_temp.t('one reminder only', 'postgres', format('select count(*)::text from public.discord_messages where kind = ''signup_reminder'' and profile_id::text like %L', u||'_'), '1');

-- ---- moved to another date: announced again, table full -----------------------------
delete from public.signups where session_id = a and player_id = (u||3)::uuid;
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (a, (u||3)::uuid, (h||3)::uuid, 'confirmed', now());
update public.sessions set seat_cap = 2, starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '1 day', general_open_at = now() + interval '1 day' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('moved: told again', 'postgres', format(told,'opening'), '2,5');
perform pg_temp.t('the old reminder is dropped', 'postgres', format(pend,'reminder'), '<null>');
perform pg_temp.t('full: offers the waitlist', 'postgres', format('select m.body from public.discord_messages m where m.profile_id = %L and m.kind = ''signup_opening'' and m.state = ''pending''', u||2), 'The table is already full. You can join the waitlist now for "ZZ Main" (%), a session of ZZ SM.'||chr(10)||'Join the waitlist%');
update public.sessions set general_open_at = now() - interval '1 minute' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('full: the reminder goes out', 'postgres', format(told,'reminder'), '2,5');
perform pg_temp.t('and offers the waitlist', 'postgres', format('select m.body from public.discord_messages m where m.profile_id = %L and m.kind = ''signup_reminder'' and m.state = ''pending''', u||2), 'Reminder:%The table is full, but you can join the waitlist%Join the waitlist%');
update public.sessions set status = 'cancelled' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('cancelled: nothing goes out', 'postgres', format(pend,'reminder'), '<null>');

-- ---- published late, no head start, nobody qualifies ---------------------------------
update public.sessions set status = 'published', starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '2 days', general_open_at = now() - interval '1 minute' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('published after it opened to all: the first message', 'postgres', format(told,'opening'), '2,5');
perform pg_temp.t('and the DM''s', 'postgres', format('select m.body from public.discord_messages m where m.profile_id = %L and m.kind = ''signup_dm'' and m.state = ''pending''', u||1), '%Everyone can sign up now.%');
perform pg_temp.t('named after its campaign: the name once', 'postgres', format('with x as (select s from public.sessions s where id = %L) select replace(private.signup_message_body(jsonb_populate_record(s, ''{"title":"zz sm "}''), ''America/Chicago'', ''signup_opening''), chr(10), ''/'') from x', a), '%"zz sm%" (%)./%');
perform pg_temp.t('no word about regulars or others', 'postgres', format('select (m.body ~* ''regular|everyone|early'')::text from public.discord_messages m where m.profile_id = %L and m.kind = ''signup_opening'' and m.state = ''pending''', u||2), 'false');
perform private.send_signup_messages();
perform pg_temp.t('and no reminder on top', 'postgres', format(told,'reminder'), '<null>');
update public.sessions set starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '1 minute', general_open_at = now() - interval '1 minute' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('same time for everyone: nothing to regulars', 'postgres', format(told,'opening'), '<null>');
perform pg_temp.t('but the DM is told', 'postgres', format(told,'dm'), '1');
delete from private.signup_notices where session_id = a and kind = 'signup_dm';
update public.discord_messages set state = 'expired' where kind = 'signup_dm' and profile_id = (u||1)::uuid;
update public.sessions set general_open_at = now() + interval '1 day', regular_n = 4, regular_m = 4 where id = a;
perform private.send_signup_messages();
perform pg_temp.t('nobody qualifies: nothing to regulars', 'postgres', format(told,'opening'), '<null>');
perform pg_temp.t('the DM hears that it''s open to all', 'postgres', format('select m.body from public.discord_messages m where m.profile_id = %L and m.kind = ''signup_dm'' and m.state = ''pending''', u||1), '%Nobody counts as a regular yet, so everyone can sign up now.%');
perform pg_temp.t('the DM turns them off', u||1, 'update public.profiles set notify_openings = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('the waiting one is dropped', 'postgres', format(pend,'dm'), '<null>');
update public.profiles set notify_openings = true where id = (u||1)::uuid;
-- a fill-in DM runs it: they are told, the campaign's DM isn't
update public.profiles set role = 'dm' where id = (u||7)::uuid;
update public.sessions set dm_id = (u||7)::uuid, starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '1 minute', general_open_at = now() + interval '1 day' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('a fill-in DM gets it instead', 'postgres', format(told,'dm'), '7');
update public.sessions set dm_id = null where id = a;

-- ---- cancelled earlier: the first message, but no reminder -----------------------------
update public.sessions set seat_cap = 9, regular_n = null, regular_m = null, starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '1 day', general_open_at = now() + interval '1 day' where id = a;
insert into public.signups(session_id, player_id, character_id, status, cancelled_at) values (a, (u||5)::uuid, (h||5)::uuid, 'cancelled', now());
perform private.send_signup_messages();
perform pg_temp.t('5 cancelled: still told when it opens', 'postgres', format(told,'opening'), '2,5');
update public.sessions set general_open_at = now() - interval '1 minute' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('but not reminded', 'postgres', format(told,'reminder'), '2');

-- ---- the overnight setting: quiet hours all day, 1 and 2 have it on ----------------------
update public.waitlist_settings set quiet_from = '00:00:01', quiet_until = '00:00';
update public.profiles set waitlist_overnight = true where id in ((u||1)::uuid, (u||2)::uuid);
update public.sessions set starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() - interval '1 day', general_open_at = now() + interval '1 day' where id = a;
perform private.send_signup_messages();
perform pg_temp.t('at night: now for who asked, later for 5', 'postgres', 'select string_agg(right(m.profile_id::text,1) || case when m.next_attempt_at <= now() then '' now'' else '' later'' end, '','' order by m.profile_id) from public.discord_messages m join private.signup_notices n on n.message_id = m.id where n.session_id = '''||a||''' and m.state = ''pending'' and n.game_date = (select (starts_at at time zone ''America/Chicago'')::date from public.sessions where id = n.session_id)', '1 now,2 now,5 later');

-- ---- own seats and waitlist offers ------------------------------------------------------
perform pg_temp.t('a waitlist message is queued', 'postgres', format('select (private.queue_waitlist_message(%L, ''waitlist_offer'', ''x'', now() + interval ''2 days'', ''America/Chicago'') is not null)::text', u||2), 'true');
perform pg_temp.t('2 turns those off', u||2, 'update public.profiles set notify_seats = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('the waiting one is dropped', 'postgres', format('select state from public.discord_messages where profile_id = %L and kind = ''waitlist_offer''', u||2), 'expired');
perform pg_temp.t('no new one is queued', 'postgres', format('select (private.queue_waitlist_message(%L, ''waitlist_offer'', ''x'', now() + interval ''2 days'', ''America/Chicago'') is null)::text', u||2), 'true');
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

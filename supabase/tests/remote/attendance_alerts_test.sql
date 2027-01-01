-- Reminding DMs to mark attendance, and the number of guests, for a hosted
-- Supabase project (dev only). Same shape as dm_reminders_test.sql: one DO block
-- that creates fake users and data, then RAISES on purpose so everything rolls
-- back. Every entry in TEST_RESULTS should have "ok": true.
-- now() doesn't move inside a transaction, so the cases move the game instead,
-- and the venue gets a time zone where it is daytime (or night) right now.
-- Needs migrations up to 20270101210000_attendance_alerts.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009d';  -- + 1..6: accounts
  h text := '93000000-0000-4000-8000-0000000000d';
  c uuid := '92000000-0000-4000-8000-0000000000d1';
  a uuid := '94000000-0000-4000-8000-0000000000d1';
  v uuid := '90000000-0000-4000-8000-0000000000d1';
  cnt text; body text;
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
  -- a time zone where it is now this hour
  execute $cf$create function pg_temp.zone(p_hour int) returns text language sql as $f$
  select 'Etc/GMT' || case when o > 0 then '-' || o when o < 0 then '+' || -o else '' end
  from (select (p_hour - extract(hour from now() at time zone 'UTC')::int + 36) % 24 - 12 as o) q
$f$$cf$;
  -- moves the game to 5 PM this many days ago, and runs the timer once
  execute $cf$create function pg_temp.at(p_id uuid, p_days int) returns void language plpgsql as $f$
begin
  update public.sessions s
  set starts_at = ((now() at time zone vn.timezone)::date - p_days + time '17:00') at time zone vn.timezone,
      ends_at   = ((now() at time zone vn.timezone)::date - p_days + time '20:00') at time zone vn.timezone
  from public.venues vn where s.id = p_id and vn.id = s.venue_id;
  perform private.send_attendance_alerts();
end $f$$cf$;

-- ---- fixtures: 1 and 2 run the campaign, 3 fills in, 4 and 5 play, 6 is an admin ----------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-aa'||g||'@example.invalid', jsonb_build_object('full_name','zz_aa_'||g,'provider_id','980'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid);
update public.profiles set role = 'admin' where id = (u||6)::uuid;
update public.profiles set display_name = 'ZZ P'||right(id::text,1) where id::text like u||'_';
insert into public.venues(id, name, timezone) values (v, 'ZZ AA Venue', pg_temp.zone(10));
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-0000000000d1', v, 'ZZ T1');
insert into public.campaigns(id, name, type_id) select c, 'ZZ AA', t.id from public.campaign_types t where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (c, (u||1)::uuid), (c, (u||2)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'Hero_'||g, c from generate_series(4,5) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status)
values (a, c, 'ZZ Main', v, '91000000-0000-4000-8000-0000000000d1', (u||3)::uuid, now() - interval '9 days', now() - interval '8 days 20 hours', 5, 'published');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (a, (u||4)::uuid, (h||4)::uuid, 'confirmed', now() - interval '10 days');

cnt := 'select string_agg(p || ''x'' || k, '','' order by p) from (select right(profile_id::text,1) p, count(*) k from public.discord_messages where kind = ''%s'' and profile_id::text like '''||u||'_'' group by 1) q';
body := 'select body from public.discord_messages where kind = ''%s'' and state = ''pending'' and profile_id::text like '''||u||'_'' order by created_at desc limit 1';

-- The database's own games have been asked about already, as far as this test knows.
insert into private.attendance_alerts(session_id, step) select id, 3 from public.sessions where id <> a on conflict do nothing;

-- ---- when ---------------------------------------------------------------------------------
perform pg_temp.at(a, 7);
perform pg_temp.t('its first week ended before the switch-on: nothing', 'postgres', format(cnt,'attendance_dm'), '<null>');
update private.settings set value = (now() - interval '60 days')::text where key = 'attendance_alerts_from';
perform pg_temp.at(a, 6);
perform pg_temp.t('six days: too early', 'postgres', format(cnt,'attendance_dm'), '<null>');
update public.venues set timezone = pg_temp.zone(8) where id = v;
perform pg_temp.at(a, 7);
perform pg_temp.t('seven days, 8 AM: too early', 'postgres', format(cnt,'attendance_dm'), '<null>');
update public.venues set timezone = pg_temp.zone(22) where id = v;
perform pg_temp.at(a, 8);
perform pg_temp.t('not after 10 PM', 'postgres', format(cnt,'attendance_dm'), '<null>');
update public.venues set timezone = pg_temp.zone(9) where id = v;
update public.sessions set status = 'cancelled' where id = a;
perform pg_temp.at(a, 7);
perform pg_temp.t('a cancelled game sends nothing', 'postgres', format(cnt,'attendance_dm'), '<null>');
update public.sessions set status = 'published' where id = a;
perform pg_temp.at(a, 7);
perform pg_temp.t('seven days, 9 AM: the fill-in DM only', 'postgres', format(cnt,'attendance_dm'), '3x1');
perform pg_temp.t('what it says', 'postgres', format(body,'attendance_dm'), 'Thanks for running "ZZ Main" (%, 5:00 PM)! When you have a moment, could you please mark who came? Until then, this game doesn''t count toward who is a regular.'||chr(10)||'Mark attendance %'||chr(10)||'You can turn these messages off on your profile.');
perform pg_temp.t('it ends at 10 PM that day', 'postgres', 'select to_char(m.expires_at at time zone vn.timezone, ''HH24:MI'') || (m.expires_at - now() < interval ''1 day'') from public.discord_messages m, public.venues vn where vn.id = '''||v||''' and m.kind = ''attendance_dm'' and m.profile_id = '''||u||'3''', '22:00true');
perform private.send_attendance_alerts();
perform pg_temp.at(a, 13);
perform pg_temp.t('once a week', 'postgres', format(cnt,'attendance_dm'), '3x1');
perform pg_temp.at(a, 14);
perform pg_temp.t('two weeks: once more', 'postgres', format(cnt,'attendance_dm'), '3x2');
perform pg_temp.t('admins: not yet', 'postgres', format(cnt,'attendance_admin')||' having bool_or(right(p,1) = ''6'')', '<null>');
perform pg_temp.at(a, 21);
perform pg_temp.t('three weeks: nothing for the DM', 'postgres', format(cnt,'attendance_dm'), '3x2');
perform pg_temp.t('but the admin', 'postgres', format(cnt,'attendance_admin'), '6x1');
perform pg_temp.t('what it says to admins', 'postgres', format(body,'attendance_admin'), 'Attendance still isn''t marked for "ZZ Main" (%), run by ZZ P3. If you know who came, could you please mark it? Thank you!'||chr(10)||'Mark attendance %');
perform pg_temp.at(a, 27);
perform pg_temp.t('then it stops', 'postgres', format(cnt,'attendance_admin'), '6x1');

-- ---- a step missed altogether is skipped ------------------------------------------------------
delete from private.attendance_alerts where session_id = a;
delete from public.discord_messages where profile_id::text like u||'_';
perform pg_temp.at(a, 15);
perform private.send_attendance_alerts();
perform pg_temp.t('first seen after two weeks: one message, not two', 'postgres', format(cnt,'attendance_dm'), '3x1');
perform pg_temp.at(a, 28);
perform pg_temp.t('four weeks: nothing any more', 'postgres', format(cnt,'attendance_admin'), '<null>');

-- ---- who ---------------------------------------------------------------------------------------
delete from private.attendance_alerts where session_id = a;
delete from public.discord_messages where profile_id::text like u||'_';
update public.sessions set dm_id = null where id = a;
perform pg_temp.at(a, 7);
perform pg_temp.t('no DM of its own: all the campaign''s DMs', 'postgres', format(cnt,'attendance_dm'), '1x1,2x1');
perform pg_temp.t('1 turns it off', u||1, 'update public.profiles set notify_attendance = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('not for someone else', u||1, 'update public.profiles set notify_attendance = false where id = '''||u||'2'' returning ''ok''', '<null>');
perform pg_temp.t('what was waiting is dropped, only for 1', 'postgres', 'select string_agg(right(profile_id::text,1) || state, '','' order by profile_id) from public.discord_messages where kind = ''attendance_dm'' and profile_id::text like '''||u||'_''', '1expired,2pending');
perform pg_temp.at(a, 14);
perform pg_temp.t('and gets no second one', 'postgres', format(cnt,'attendance_dm'), '1x1,2x2');
perform pg_temp.at(a, 21);
perform pg_temp.t('admins are told who the DMs are', 'postgres', format(body,'attendance_admin'), '%run by ZZ P1 and ZZ P2.%');
delete from private.attendance_alerts where session_id = a;
delete from public.discord_messages where profile_id::text like u||'_';
update public.sessions set dm_id = (u||6)::uuid where id = a;
perform pg_temp.at(a, 21);
perform pg_temp.t('an admin who ran it isn''t asked a third time', 'postgres', format(cnt,'attendance_admin'), '<null>');
update public.sessions set dm_id = (u||3)::uuid where id = a;
delete from private.attendance_alerts where session_id = a;
insert into private.ended_session_dms(session_id, profile_id) values (a, (u||3)::uuid);
perform pg_temp.at(a, 7);
perform pg_temp.t('a DM who left: the campaign''s DMs', 'postgres', format(cnt,'attendance_dm'), '2x1');
delete from private.ended_session_dms where session_id = a;

-- ---- what it says ----------------------------------------------------------------------------------
delete from private.attendance_alerts where session_id = a;
delete from public.discord_messages where profile_id::text like u||'_';
insert into public.campaign_regulars(campaign_id, player_id) values (c, (u||4)::uuid);
perform pg_temp.at(a, 7);
perform pg_temp.t('own list of regulars: no line about them', 'postgres', format(body,'attendance_dm'), 'Thanks for running %mark who came?'||chr(10)||'Mark attendance %');
delete from public.campaign_regulars where campaign_id = c;
delete from private.attendance_alerts where session_id = a;
delete from public.discord_messages where profile_id::text like u||'_';
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a;
perform pg_temp.at(a, 7);
perform pg_temp.t('nobody had a seat', 'postgres', format(body,'attendance_dm'), 'Nobody had a seat in "ZZ Main" (%). Did it take place?'||chr(10)||'If it did, could you please record who came? If not, please mark it as cancelled. Thank you!'||chr(10)||'You can do both %');

-- ---- the list, guests, marking, cancelling --------------------------------------------------------------
perform pg_temp.t('the fill-in DM sees it in the list', u||3, 'select string_agg(title || confirmed || ''/'' || seat_cap, '','') from public.unmarked_games() where session_id = '''||a||'''', 'ZZ Main0/5');
perform pg_temp.t('so does the campaign''s DM', u||1, 'select count(*)::text from public.unmarked_games() where session_id = '''||a||'''', '1');
perform pg_temp.t('and an admin', u||6, 'select count(*)::text from public.unmarked_games() where session_id = '''||a||'''', '1');
perform pg_temp.t('not a player', u||4, 'select count(*)::text from public.unmarked_games()', '0');
perform pg_temp.t('not someone signed out', 'postgres', 'select has_function_privilege(''anon'', ''public.unmarked_games()'', ''execute'')::text', 'false');
perform pg_temp.t('a player can''t save guests', u||4, 'select public.save_attendance('''||a||''', ''{}'', ''{}'', 2)::text', 'ERR: NOT_ALLOWED');
perform pg_temp.t('51 guests are refused', u||3, 'select public.save_attendance('''||a||''', ''{}'', ''{}'', 51)::text', 'ERR: ATTENDANCE_BAD_GUESTS');
perform pg_temp.t('so are -1', u||3, 'select public.save_attendance('''||a||''', ''{}'', ''{}'', -1)::text', 'ERR: ATTENDANCE_BAD_GUESTS');
perform pg_temp.t('only guests came: saved', u||3, 'select public.save_attendance('''||a||''', ''{}'', ''{}'', 2)::text', '');
perform pg_temp.t('the DM reads the number', u||3, 'select guests::text from public.attendance_sheets where session_id = '''||a||'''', '2');
perform pg_temp.t('a player doesn''t', u||4, 'select guests::text from public.attendance_sheets where session_id = '''||a||'''', '<null>');
perform pg_temp.t('the older site keeps the number', u||3, 'select public.save_attendance(p_session_id => '''||a||''', p_came => array['''||u||'5'']::uuid[], p_absent => ''{}'')::text', '');
perform pg_temp.t('still 2', 'postgres', 'select guests::text from public.attendance_sheets where session_id = '''||a||'''', '2');
perform pg_temp.t('marked: off the list', u||3, 'select count(*)::text from public.unmarked_games() where session_id = '''||a||'''', '0');
perform private.send_attendance_alerts();
perform pg_temp.t('marked: what was waiting is dropped', 'postgres', format(body,'attendance_dm'), '<null>');
perform pg_temp.at(a, 14);
perform pg_temp.t('marked: no second message', 'postgres', format(cnt,'attendance_dm'), '3x1');
delete from public.attendance_sheets where session_id = a;
perform pg_temp.at(a, 14);
perform pg_temp.t('(not marked: a message)', 'postgres', format(cnt,'attendance_dm'), '3x2');
perform pg_temp.t('the DM says it didn''t happen', u||3, 'update public.sessions set status = ''cancelled'' where id = '''||a||''' returning ''ok''', 'ok');
perform private.send_attendance_alerts();
perform pg_temp.t('cancelled: what was waiting is dropped', 'postgres', format(body,'attendance_dm'), '<null>');
perform pg_temp.t('and it''s off the list', u||3, 'select count(*)::text from public.unmarked_games() where session_id = '''||a||'''', '0');
perform pg_temp.at(a, 21);
perform pg_temp.t('and admins aren''t asked', 'postgres', format(cnt,'attendance_admin'), '<null>');
perform pg_temp.t('players cannot run the sender', u||4, 'select private.send_attendance_alerts()::text', 'ERR: permission denied%');
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

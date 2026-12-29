-- The message to the DM 90 minutes before a session, for a hosted Supabase
-- project (dev only). Same shape as signup_messages_test.sql: one DO block that
-- creates fake users and data, then RAISES on purpose so everything rolls back.
-- Every entry in TEST_RESULTS should have "ok": true.
-- It runs the timer's own function, so real sessions are looked at too; what
-- that would queue is rolled back with the rest. now() doesn't move inside a
-- transaction, so the cases move the session instead.
-- Needs migrations up to 20261228234500_dm_reminders.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009e';  -- + 1..6: accounts
  h text := '93000000-0000-4000-8000-0000000000e';
  c uuid := '92000000-0000-4000-8000-0000000000e1';
  a uuid := '94000000-0000-4000-8000-0000000000e1';
  v uuid := '90000000-0000-4000-8000-0000000000e1';
  cnt text; body text; mv text;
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
  -- moves the session (start = now + p) and runs the timer once
  execute $cf$create function pg_temp.at(p_id uuid, p interval) returns void language plpgsql as $f$
begin
  update public.sessions set starts_at = now() + p, ends_at = now() + p + interval '3 hours' where id = p_id;
  perform private.send_dm_reminders();
end $f$$cf$;

-- ---- fixtures: 1 and 2 run the campaign, 3 fills in, 4-6 play ------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-dr'||g||'@example.invalid', jsonb_build_object('full_name','zz_dr_'||g,'provider_id','970'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid);
update public.profiles set display_name = 'ZZ P'||right(id::text,1) where id::text like u||'_';
insert into public.venues(id, name, timezone) values (v, 'ZZ DR Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-0000000000e1', v, 'ZZ T1');
insert into public.campaigns(id, name, type_id) select c, 'ZZ DR', t.id from public.campaign_types t where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (c, (u||1)::uuid), (c, (u||2)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'Hero_'||g, c from generate_series(4,6) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
values (a, c, 'ZZ Main', v, '91000000-0000-4000-8000-0000000000e1', (u||3)::uuid, now() + interval '89 minutes', now() + interval '4 hours', 3, 'draft', now() - interval '2 days', now() - interval '1 day');

-- who got how many of a kind, e.g. "3x1"; the latest body
cnt := 'select string_agg(p || ''x'' || k, '','' order by p) from (select right(profile_id::text,1) p, count(*) k from public.discord_messages where kind = ''%s'' and profile_id::text like '''||u||'_'' group by 1) q';
body := 'select body from public.discord_messages where kind = ''%s'' and profile_id = '''||u||'%s'' order by body like ''%%%s%%'' desc limit 1';

-- ---- when --------------------------------------------------------------------------------
perform private.send_dm_reminders();
perform pg_temp.t('a draft sends nothing', 'postgres', format(cnt,'dm_reminder'), '<null>');
update public.sessions set status = 'published' where id = a;
perform pg_temp.at(a, interval '91 minutes');
perform pg_temp.t('91 minutes: too early', 'postgres', format(cnt,'dm_reminder'), '<null>');
perform pg_temp.at(a, interval '87 minutes');
perform pg_temp.t('87 minutes, not told before: waits', 'postgres', format(cnt,'dm_reminder'), '<null>');
perform pg_temp.at(a, interval '31 minutes');
perform pg_temp.t('31 minutes: still waits', 'postgres', format(cnt,'dm_reminder'), '<null>');
perform pg_temp.at(a, interval '27 minutes');
perform pg_temp.t('27 minutes: too late', 'postgres', format(cnt,'dm_reminder'), '<null>');
perform pg_temp.at(a, interval '30 minutes');
perform pg_temp.t('30 minutes: sent, to the fill-in DM only', 'postgres', format(cnt,'dm_reminder'), '3x1');
perform pg_temp.t('it says 30 minutes, and that nobody signed up', 'postgres', format(body,'dm_reminder',3,''), 'Your session "ZZ Main" starts in roughly 30 minutes, at %M at ZZ T1 in ZZ DR Venue.%Nobody has signed up yet.%See the current list%turn these messages off%');
perform private.send_dm_reminders();
perform pg_temp.t('once', 'postgres', format(cnt,'dm_reminder'), '3x1');

-- ---- 90 minutes, after a move, with players --------------------------------------------------
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values
  (a, (u||4)::uuid, (h||4)::uuid, 'confirmed', now() - interval '2 hours'), (a, (u||5)::uuid, (h||5)::uuid, 'confirmed', now() - interval '1 hour');
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values (a, (u||6)::uuid, (h||6)::uuid, 'waitlist', 1);
perform pg_temp.at(a, interval '90 minutes');
perform pg_temp.t('moved: sent again', 'postgres', format(cnt,'dm_reminder'), '3x2');
perform pg_temp.t('the one still waiting for the old time is dropped', 'postgres', 'select count(*)::text from public.discord_messages where kind = ''dm_reminder'' and state = ''pending'' and profile_id::text like '''||u||'_''', '1');
perform pg_temp.t('no roster message for the move', 'postgres', format(cnt,'dm_roster_change'), '<null>');
perform pg_temp.t('what it says', 'postgres', format(body,'dm_reminder',3,'roughly 90'), 'Your session "ZZ Main" starts in roughly 90 minutes, at %'||chr(10)||chr(10)||'**2 of 3 seats are taken:**'||chr(10)||'• ZZ P4, playing Hero\\_4'||chr(10)||'• ZZ P5, playing Hero\\_5'||chr(10)||chr(10)||'**Waitlist:** 1 player'||chr(10)||'%');
perform pg_temp.t('sent at once, whatever the hour, and ends at the start', 'postgres', 'select bool_and(m.next_attempt_at <= now() and m.expires_at = s.starts_at)::text from public.discord_messages m join private.dm_reminders d on d.message_id = m.id join public.sessions s on s.id = d.session_id where s.id = '''||a||'''', 'true');

-- ---- changes afterwards -------------------------------------------------------------------------
perform private.send_dm_reminders();
perform pg_temp.t('no change, no message', 'postgres', format(cnt,'dm_roster_change'), '<null>');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and player_id = (u||4)::uuid;
update public.signups set status = 'confirmed', confirmed_at = now(), waitlist_rank = null where session_id = a and player_id = (u||6)::uuid;
perform private.send_dm_reminders();
perform pg_temp.t('one out, one in: one message', 'postgres', format(cnt,'dm_roster_change'), '3x1');
perform pg_temp.t('and what it says', 'postgres', format(body,'dm_roster_change',3,''), 'Change for your session "ZZ Main" at %M:'||chr(10)||'• ZZ P4, playing Hero\\_4, no longer has a seat'||chr(10)||'• ZZ P6, playing Hero\\_6, has a seat now'||chr(10)||'2 of 3 seats are taken now.'||chr(10)||'See the current list%');
perform private.send_dm_reminders();
perform pg_temp.t('told once', 'postgres', format(cnt,'dm_roster_change'), '3x1');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and player_id = (u||5)::uuid;
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (a, (u||5)::uuid, (h||5)::uuid, 'confirmed', now());
perform private.send_dm_reminders();
perform pg_temp.t('gave up a seat and took it back at once: no message', 'postgres', format(cnt,'dm_roster_change'), '3x1');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and player_id = (u||5)::uuid and status = 'confirmed';
perform private.send_dm_reminders();
perform pg_temp.t('the next change is told too', 'postgres', format(cnt,'dm_roster_change'), '3x2');

-- ---- who -------------------------------------------------------------------------------------------
update public.sessions set dm_id = null where id = a;
perform pg_temp.at(a, interval '89 minutes');
perform pg_temp.t('no DM of its own: all the campaign''s DMs', 'postgres', format(cnt,'dm_reminder'), '1x1,2x1,3x2');
perform pg_temp.t('1 turns it off', u||1, 'update public.profiles set notify_reminders = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('not for someone else', u||1, 'update public.profiles set notify_reminders = false where id = '''||u||'2'' returning ''ok''', '<null>');
perform pg_temp.t('what was waiting is dropped, only for 1', 'postgres', 'select string_agg(right(profile_id::text,1) || state, '','' order by profile_id) from public.discord_messages where kind = ''dm_reminder'' and profile_id::text in ('''||u||'1'','''||u||'2'')', '1expired,2pending');
perform pg_temp.at(a, interval '90 minutes');
perform pg_temp.t('and gets no new one', 'postgres', format(cnt,'dm_reminder'), '1x1,2x2,3x2');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and status = 'confirmed';
perform private.send_dm_reminders();
perform pg_temp.t('nor a change', 'postgres', format(cnt,'dm_roster_change'), '2x1,3x2');
update public.sessions set status = 'cancelled' where id = a;
perform private.send_dm_reminders();
perform pg_temp.t('cancelled: a reminder still waiting is dropped', 'postgres', 'select count(*)::text from public.discord_messages where kind = ''dm_reminder'' and state = ''pending'' and profile_id::text like '''||u||'_''', '0');

-- ---- a full big table fits in a Discord message -------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select ('00000000-0000-4000-8000-000000009f'||lpad(g::text,2,'0'))::uuid, 'zz-df'||g||'@example.invalid', jsonb_build_object('full_name','zz_df_'||g,'provider_id','971'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,50) g;
update public.profiles set display_name = repeat('*',64) where id::text like '00000000-0000-4000-8000-000000009f__';
insert into public.characters(id, owner_id, name, campaign_id)
  select ('93000000-0000-4000-8000-000000009f'||lpad(g::text,2,'0'))::uuid, ('00000000-0000-4000-8000-000000009f'||lpad(g::text,2,'0'))::uuid, repeat('_',64), c from generate_series(1,50) g;
update public.sessions set status = 'published', seat_cap = 50, title = repeat('*',120) where id = a;
insert into public.signups(session_id, player_id, character_id, status, confirmed_at)
  select a, owner_id, id, 'confirmed', now() from public.characters where id::text like '93000000-0000-4000-8000-000000009f__';
perform pg_temp.at(a, interval '88 minutes 30 seconds');
perform pg_temp.t('50 long names: cut, with a count', 'postgres', format('select (length(body) <= 2000)::text || '' '' || substring(body from ''and [0-9]+ more'') from public.discord_messages where kind = ''dm_reminder'' and state = ''pending'' and profile_id = %L', u||2), 'true and 4_ more');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and status = 'confirmed';
perform private.send_dm_reminders();
perform pg_temp.t('and when all of them leave', 'postgres', format('select max(length(body) + case when body like ''%%more, no longer has a seat%%'' then 0 else 9000 end)::text from public.discord_messages where kind = ''dm_roster_change'' and profile_id = %L and body like ''%%more%%''', u||2), '___');
perform pg_temp.t('players cannot run the sender', u||4, 'select private.send_dm_reminders()::text', 'ERR: permission denied%');
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

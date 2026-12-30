-- Failure alerts, for a hosted Supabase project (dev only). One DO block that
-- creates fake users and problems, then RAISES on purpose so everything rolls
-- back. Every entry in TEST_RESULTS should have "ok": true.
-- Real admins and messages are left out of the way inside the transaction.
-- The timed-job cases need to write pg_cron's log, so they run only where
-- pg_cron is missing, on a stand-in. Needs 20261230070000_failure_alerts.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009b';  -- 1 admin, 2 admin (overnight on), 3 admin with it off, 4 DM, 5 6 7 players
  probs text; told text; body text; fake_cron boolean := to_regclass('cron.job') is null;
  v_s uuid; v_c uuid;
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who = 'anon' then
    execute 'set local role anon';
  elsif p_who <> 'postgres' then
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
  -- Time can't pass in a transaction: move what is remembered back instead.
  execute $cf$create function pg_temp.later(p interval) returns void language sql as $f$
    update private.app_problems set first_seen = first_seen - p, last_seen = last_seen - p;
    update private.app_problems_told set told_at = told_at - p;
  $f$$cf$;

if fake_cron then
  create schema cron;
  create table cron.job (jobid bigint primary key, jobname text, active boolean);
  create table cron.job_run_details (runid bigserial primary key, jobid bigint, status text, return_message text, start_time timestamptz);
  insert into cron.job select row_number() over (), jobname, true from private.minute_jobs();
  insert into cron.job_run_details (jobid, status, start_time)
    select jobid, 'succeeded', now() - (4 - g) * interval '1 minute' from generate_series(1,3) g, cron.job;
end if;

update public.profiles set notify_problems = false;
delete from public.discord_messages; delete from private.channel_posts; delete from private.app_problems; delete from private.waitlist_errors;
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-fa'||g||'@example.invalid', jsonb_build_object('full_name','zz_fa_'||g,'provider_id','961'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,7) g;
update public.profiles set role = 'admin' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid);
update public.profiles set role = 'dm' where id = (u||4)::uuid;
update public.profiles set waitlist_overnight = true where id = (u||2)::uuid;
delete from public.discord_messages;
update public.waitlist_settings set quiet_from = '23:59:59', quiet_until = '00:00';  -- never quiet

probs := 'select string_agg(key, '','' order by key) from private.find_problems() where key not like ''job%''';
told := 'select string_agg(right(profile_id::text,1), '','' order by profile_id) from public.discord_messages where kind = ''app_problem'' and state = ''pending''';
body := 'select body from public.discord_messages where kind = ''app_problem'' and state = ''pending'' and profile_id = '''||u||'1''';

perform pg_temp.t('3 turns it off', u||3, 'update public.profiles set notify_problems = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('nothing wrong', 'postgres', probs, '<null>');

-- a player's own settings are not a problem of the app
insert into public.discord_messages (profile_id, kind, body, state, last_error) values ((u||5)::uuid, 'test', 'x', 'failed', 'discord_50007'), ((u||6)::uuid, 'test', 'x', 'failed', 'discord_50278');
perform pg_temp.t('unreachable players: no problem', 'postgres', probs, '<null>');
perform pg_temp.t('but listed', u||1, 'select string_agg(player_name||'' ''||reason, '','' order by player_name) from public.list_unreachable_players()', 'zz_fa_5 discord_50007,zz_fa_6 discord_50278');
perform pg_temp.t('not for DMs', u||4, 'select count(*)::text from public.list_unreachable_players()', '0');
insert into public.discord_messages (profile_id, kind, body, state, sent_at, updated_at) values ((u||5)::uuid, 'test', 'x', 'sent', now() + interval '1 second', now() + interval '1 second');
perform pg_temp.t('off the list once a message arrives', u||1, 'select string_agg(player_name, '','') from public.list_unreachable_players()', 'zz_fa_6');
delete from public.discord_messages;

-- stuck messages
insert into public.discord_messages (profile_id, kind, body, next_attempt_at) values ((u||5)::uuid, 'test', 'x', now() - interval '5 minutes');
perform pg_temp.t('5 minutes late: not yet', 'postgres', probs, '<null>');
update public.discord_messages set next_attempt_at = now() - interval '11 minutes';
perform pg_temp.t('11 minutes late: stuck', 'postgres', probs, 'messages_stuck');
perform pg_temp.t('the outside checker sees it', 'anon', 'select public.app_alive()::text', 'false');
perform private.check_app();
perform pg_temp.t('admins told, not 3 (off) or 4 (DM)', 'postgres', told, '1,2');
perform pg_temp.t('what it says', 'postgres', body, '**Something in the signup app isn''t working:**'||chr(10)||'- Discord messages aren''t being sent (since <t:%:f>)%turn these messages off%');
perform private.check_app();
perform pg_temp.t('not told twice', 'postgres', told, '1,2');
delete from public.discord_messages where kind = 'app_problem';
perform pg_temp.later('23 hours'); perform private.check_app();
perform pg_temp.t('nor the same day', 'postgres', told, '<null>');
perform pg_temp.later('1 hour'); perform private.check_app();
perform pg_temp.t('again a day later', 'postgres', told, '1,2');
delete from public.discord_messages;
perform private.check_app();
perform pg_temp.t('just gone: no message yet', 'postgres', told, '<null>');
perform pg_temp.t('outside checker is fine again', 'anon', 'select public.app_alive()::text', case when fake_cron then 'true' else '%' end);
perform pg_temp.later('31 minutes'); perform private.check_app();
perform pg_temp.t('over: told once', 'postgres', told, '1,2');
perform pg_temp.t('what that says', 'postgres', body, '**Working again:**'||chr(10)||'- Discord messages aren''t being sent%');
delete from public.discord_messages; perform private.check_app();
perform pg_temp.t('only once', 'postgres', told, '<null>');
perform pg_temp.t('the page still lists it as over', u||1, 'select string_agg(key||'' ''||(ended_at is not null), '','') from public.list_app_problems() where key not like ''job%''', 'messages_stuck true');
perform pg_temp.t('no rows for a DM', u||4, 'select count(*)::text from public.list_app_problems()', '0');
perform pg_temp.t('no access signed out', 'anon', 'select count(*)::text from public.list_app_problems()', 'ERR: permission denied%');
perform pg_temp.t('no direct look', u||1, 'select count(*)::text from private.find_problems()', 'ERR: permission denied%');

-- quiet hours
update public.waitlist_settings set quiet_from = '00:00:01', quiet_until = '00:00';  -- quiet all day
insert into public.discord_messages (profile_id, kind, body, next_attempt_at) values ((u||5)::uuid, 'test', 'x', now() - interval '11 minutes');
perform private.check_app();
perform pg_temp.t('at night only for whoever asked', 'postgres', told, '2');
update public.waitlist_settings set quiet_from = '23:59:59', quiet_until = '00:00';
perform private.check_app();
perform pg_temp.t('1 hears in the morning, 2 not again', 'postgres', told, '1,2');
perform pg_temp.t('1 turns it off: the waiting one is dropped', u||1, 'update public.profiles set notify_problems = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('only that one', 'postgres', told, '2');
delete from public.discord_messages; delete from private.app_problems;

-- the bot
insert into public.discord_messages (profile_id, kind, body, last_error, attempts, next_attempt_at) values ((u||5)::uuid, 'test', 'x', 'discord_bad_token', 1, now() + interval '1 minute');
perform pg_temp.t('refused token', 'postgres', probs, 'bot_refused');
insert into public.discord_messages (profile_id, kind, body, state, sent_at) values ((u||5)::uuid, 'test', 'x', 'sent', now() + interval '1 second');
perform pg_temp.t('over once one arrives', 'postgres', probs, '<null>');
delete from public.discord_messages;
insert into public.discord_messages (profile_id, kind, body, state, last_error) select (u||g)::uuid, 'signup_opening', 'x', 'failed', 'discord_50278' from generate_series(5,7) g;
perform pg_temp.t('three players without a shared server', 'postgres', probs, 'bot_out');
delete from public.discord_messages;

-- other failures
insert into public.discord_messages (profile_id, kind, body, state, last_error) values ((u||5)::uuid, 'test', 'x', 'failed', 'discord_http_500');
insert into public.discord_messages (profile_id, kind, body, last_error, attempts, next_attempt_at) values ((u||5)::uuid, 'test', 'x', 'discord_timeout', 2, now() + interval '1 minute');
perform pg_temp.t('failed for another reason', 'postgres', 'select detail from private.find_problems() where key = ''messages_failing''', '1 in the last day: discord_http_500');
update public.discord_messages set attempts = 3 where state = 'pending';
perform pg_temp.t('third try counts too', 'postgres', 'select detail from private.find_problems() where key = ''messages_failing''', '2 in the last day: discord_http_500, discord_timeout');
delete from public.discord_messages;

-- a session with a waitlist that fails, and a channel post
insert into public.venues (id, name, timezone) values ((u||'a')::uuid, 'zz fa venue', 'America/Chicago');
insert into public.game_tables (id, venue_id, name) values ((u||'b')::uuid, (u||'a')::uuid, 'zz');
insert into public.campaigns (name, type_id) select 'zz fa campaign', id from public.campaign_types limit 1 returning id into v_c;
insert into public.campaign_staff (campaign_id, profile_id) values (v_c, (u||4)::uuid);
insert into public.sessions (campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  values (v_c, 'zz fa game', (u||'a')::uuid, (u||'b')::uuid, (u||4)::uuid, now() + interval '30 days', now() + interval '30 days 3 hours', 4, 'published', now(), now()) returning id into v_s;
insert into public.characters (id, owner_id, name, campaign_id) values ((u||'c')::uuid, (u||5)::uuid, 'zz', v_c);
insert into public.signups (session_id, player_id, character_id, status, waitlist_rank) values (v_s, (u||5)::uuid, (u||'c')::uuid, 'waitlist', 1);
delete from private.channel_posts;
execute 'alter function private.advance_waitlist(uuid, uuid) rename to advance_waitlist_kept';
execute $cf$create function private.advance_waitlist(a uuid, b uuid default null) returns void language plpgsql as $f$ begin raise exception 'broken on purpose'; end $f$$cf$;
perform private.advance_all_waitlists(); perform private.advance_all_waitlists();
perform pg_temp.t('two failures: not yet', 'postgres', 'select key from private.find_problems() where key = ''waitlist:'||v_s||'''', '<null>');
perform private.advance_all_waitlists();
perform pg_temp.t('three in a row: a problem', 'postgres', 'select label||''/''||detail from private.find_problems() where key = ''waitlist:'||v_s||'''', 'A waitlist is stuck: zz fa game/broken on purpose');
drop function private.advance_waitlist(uuid, uuid);
execute 'alter function private.advance_waitlist_kept(uuid, uuid) rename to advance_waitlist';
perform private.advance_all_waitlists();
perform pg_temp.t('works again: gone', 'postgres', 'select count(*)::text from private.waitlist_errors where session_id = '''||v_s||'''', '0');
delete from public.discord_messages;
insert into private.channel_posts (session_id, game_date, channel_id, body, state, last_error) values (v_s, current_date + 30, '1', 'x', 'failed', 'discord_50013');
perform pg_temp.t('refused channel post', 'postgres', 'select label||''/''||detail from private.find_problems() where key like ''post:%''', 'The channel post for a game failed: zz fa game/discord_50013');
update private.channel_posts set last_error = 'discord_10008';
perform pg_temp.t('a post somebody deleted is no problem', 'postgres', 'select key from private.find_problems() where key like ''post:%''', '<null>');

if fake_cron then
  perform pg_temp.t('all jobs run', 'postgres', 'select key from private.find_problems()', '<null>');
  insert into cron.job_run_details (jobid, status, return_message, start_time) select jobid, 'failed', 'ERROR: boom', now() from cron.job, generate_series(1,2) where jobname = 'dm-reminders';
  perform pg_temp.t('two failed runs: not yet', 'postgres', 'select key from private.find_problems()', '<null>');
  insert into cron.job_run_details (jobid, status, return_message, start_time) select jobid, 'failed', 'ERROR: boom', now() from cron.job where jobname = 'dm-reminders';
  perform pg_temp.t('three', 'postgres', 'select key||''/''||detail||''/''||blocks_alerts from private.find_problems()', 'job_failed:dm-reminders/ERROR: boom/false');
  perform pg_temp.t('alerts can still get out', 'anon', 'select public.app_alive()::text', 'true');
  delete from cron.job_run_details where status = 'failed';
  update cron.job set active = false where jobname = 'channel-posts';
  delete from cron.job where jobname = 'dm-reminders';
  perform pg_temp.t('switched off, missing', 'postgres', 'select string_agg(key||'' ''||detail, '','' order by key) from private.find_problems()', 'job_stopped:channel-posts The job is switched off.,job_stopped:dm-reminders The job is missing.');
  update cron.job_run_details set start_time = start_time - interval '20 minutes';
  perform pg_temp.t('no run at all: every job, and the outside checker knows', 'anon', 'select public.app_alive()::text', 'false');
end if;
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

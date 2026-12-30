-- The post in the Discord channel, for a hosted Supabase project (dev only).
-- Same shape as signup_messages_test.sql: one DO block that creates fake data,
-- then RAISES on purpose so everything rolls back. Every entry in TEST_RESULTS
-- should have "ok": true. Nothing is sent: the sender never sees these rows.
-- Needs migrations up to 20261226240000_channel_posts.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009e';  -- + 1..4: accounts
  h text := '93000000-0000-4000-8000-0000000000e';
  c uuid := '92000000-0000-4000-8000-0000000000e1';
  a uuid := '94000000-0000-4000-8000-0000000000e1';  -- the session
  b uuid := '94000000-0000-4000-8000-0000000000e2';  -- another table
  v uuid := '90000000-0000-4000-8000-0000000000e1';
  txt text := 'select body from private.channel_posts where session_id = ''94000000-0000-4000-8000-0000000000e1'' order by created_at, game_date limit 1';
  cnt text := 'select count(*)::text || '' '' || count(*) filter (where skipped) from private.channel_posts where session_id = ''94000000-0000-4000-8000-0000000000e%s''';
  st text := 'select concat_ws('' '', state, attempts, last_error, discord_message_id, body is not distinct from sent_body) from private.channel_posts where session_id = ''94000000-0000-4000-8000-0000000000e1'' order by game_date limit 1';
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

-- Real sessions out of the way, so that claiming only finds the fake ones.
update private.channel_posts set skipped = true;
insert into private.settings(key, value) values ('discord_channel_id', '77') on conflict (key) do update set value = '77';
update public.waitlist_settings set quiet_from = '23:59:59', quiet_until = '00:00';  -- no quiet hours

insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-cp'||g||'@example.invalid', jsonb_build_object('full_name','zz_cp_'||g,'provider_id','981'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,4) g;
insert into public.venues(id, name, timezone) values (v, 'ZZ CP Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('91000000-0000-4000-8000-0000000000e1', v, 'ZZ T1'), ('91000000-0000-4000-8000-0000000000e2', v, 'ZZ T2');
insert into public.campaigns(id, name, type_id) select c, 'ZZ *CP*', t.id from public.campaign_types t where t.key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ZZ CP '||g, c from generate_series(1,4) g;
-- 1 is a regular.
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-0000000000e'||g)::uuid, c, date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('95000000-0000-4000-8000-0000000000e'||d)::uuid, (u||1)::uuid, true from generate_series(1,4) d;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
values
 (a, c, 'ZZ [x](y) @everyone', v, '91000000-0000-4000-8000-0000000000e1', now() + interval '4 days', now() + interval '4 days 3 hours', 2, 'published', now() - interval '1 hour', now() + interval '1 day'),
 (b, c, 'ZZ *CP*', v, '91000000-0000-4000-8000-0000000000e2', now() + interval '4 days', now() + interval '4 days 3 hours', 1, 'draft', now() - interval '2 hours', now() - interval '1 hour');

-- ---- when ----------------------------------------------------------------------------------
perform private.refresh_channel_posts();
perform pg_temp.t('regulars only: no post', 'postgres', format(cnt,1), '0 0');
perform pg_temp.t('a draft: no post', 'postgres', format(cnt,2), '0 0');
update public.waitlist_settings set quiet_from = '00:00:01', quiet_until = '00:00';  -- always quiet
update public.sessions set general_open_at = now() - interval '1 minute' where id = a;
perform private.refresh_channel_posts();
perform pg_temp.t('at night it waits', 'postgres', format(cnt,1), '0 0');
update public.waitlist_settings set quiet_from = '23:59:59', quiet_until = '00:00';
perform private.refresh_channel_posts();
perform private.refresh_channel_posts();
perform pg_temp.t('open to everyone: one post', 'postgres', format(cnt,1), '1 0');
perform pg_temp.t('what it says, names as typed', 'postgres', txt,
  '**Signup is open to everyone: "ZZ \\[x\\]\\(y\\) @everyone"**'||chr(10)||'ZZ \\*CP\\*, %'||chr(10)||'2 of 2 seats left'||chr(10)||'Sign up%');
perform pg_temp.t('players cannot read posts', u||1, 'select count(*)::text from private.channel_posts', 'ERR: permission denied%');
perform pg_temp.t('players cannot take them', u||1, 'select count(*)::text from public.claim_channel_posts(5)', 'ERR: permission denied%');
perform pg_temp.t('or finish them', u||1, 'select public.finish_channel_post(gen_random_uuid(), 1::smallint, ''sent'')::text', 'ERR: permission denied%');

-- ---- sending and editing ---------------------------------------------------------------------
perform pg_temp.t('the sender takes it', 'postgres', 'select concat_ws(''|'', channel_id, coalesce(discord_message_id, ''new''), attempt) from public.claim_channel_posts(5)', '77|new|1');
perform pg_temp.t('only once', 'postgres', 'select count(*)::text from public.claim_channel_posts(5)', '0');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (a, (u||1)::uuid, (h||1)::uuid, 'confirmed', now());
perform private.refresh_channel_posts();
perform pg_temp.t('sent', 'postgres', 'select public.finish_channel_post(id, 1::smallint, ''sent'', null, null, ''555'')::text from private.channel_posts where session_id = '''||a||'''', 'true');
perform pg_temp.t('a seat went meanwhile: due again', 'postgres', st, 'idle 0 555 f');
perform pg_temp.t('the new text', 'postgres', txt, '%1 of 2 seats left%');
perform pg_temp.t('taken as an edit', 'postgres', 'select concat_ws(''|'', discord_message_id, attempt) from public.claim_channel_posts(5)', '555|1');
perform pg_temp.t('Discord is down', 'postgres', 'select public.finish_channel_post(id, 1::smallint, ''retry'', ''discord_http_502'')::text from private.channel_posts where session_id = '''||a||'''', 'true');
perform pg_temp.t('tried again later', 'postgres', st, 'idle 1 discord_http_502 555 f');
update private.channel_posts set next_attempt_at = now(), attempts = 4 where session_id = a;
perform public.claim_channel_posts(5);
perform public.finish_channel_post(p.id, 5::smallint, 'retry', 'discord_http_502') from private.channel_posts p where p.session_id = a;
perform pg_temp.t('given up after 5', 'postgres', st, 'failed 5 discord_http_502 555 f');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values (a, (u||2)::uuid, (h||2)::uuid, 'confirmed', now());
perform private.refresh_channel_posts();
perform pg_temp.t('a new text gets new tries', 'postgres', st, 'idle 0 discord_http_502 555 f');
perform pg_temp.t('full: the waitlist', 'postgres', txt, '**Signup is open to everyone:%The table is full, but you can join the waitlist%Join the waitlist%');
perform public.claim_channel_posts(5);
perform public.finish_channel_post(p.id, 1::smallint, 'sent', null, null, '555') from private.channel_posts p where p.session_id = a;
perform pg_temp.t('up to date', 'postgres', st, 'idle 0 555 t');
perform private.refresh_channel_posts();
perform pg_temp.t('nothing changed: nothing to send', 'postgres', 'select count(*)::text from public.claim_channel_posts(5)', '0');

-- ---- the game changes -------------------------------------------------------------------------
update public.sessions set status = 'cancelled' where id = a;
perform private.refresh_channel_posts();
perform pg_temp.t('cancelled', 'postgres', txt, '**Cancelled: "ZZ%"**'||chr(10)||'ZZ \\*CP\\*, %');
perform pg_temp.t('cancelled: no signup link', 'postgres', 'select (body like ''%Sign up%'')::text from private.channel_posts where session_id = '''||a||'''', 'false');
update public.sessions set status = 'published', starts_at = starts_at + interval '7 days', ends_at = ends_at + interval '7 days', priority_open_at = now() + interval '4 days', general_open_at = now() + interval '7 days' where id = a;
perform private.refresh_channel_posts();
perform pg_temp.t('moved', 'postgres', txt, '**Moved: "ZZ%"**%now %(was %)%Details%');
perform pg_temp.t('no new post before it reopens', 'postgres', format(cnt,1), '1 0');
update public.sessions set priority_open_at = now() - interval '2 hours', general_open_at = now() - interval '1 hour' where id = a;
perform private.refresh_channel_posts();
perform pg_temp.t('reopened: a new post', 'postgres', format(cnt,1), '2 0');
perform pg_temp.t('the old one still says moved', 'postgres', 'select body from private.channel_posts where session_id = '''||a||''' order by game_date limit 1', '**Moved:%');
update private.channel_posts set state = 'failed', last_error = 'discord_10008' where session_id = a and discord_message_id = '555';
update public.sessions set status = 'cancelled' where id = a;
perform private.refresh_channel_posts();
perform pg_temp.t('somebody deleted the post: left alone', 'postgres', st, 'failed 0 discord_10008 555 f');
perform pg_temp.t('cancelled before it was posted: never posted', 'postgres', format(cnt,1), '2 1');

-- ---- other cases --------------------------------------------------------------------------------
update public.sessions set status = 'published', general_open_at = now() + interval '1 day', regular_n = 4, regular_m = 4 where id = b;
delete from public.attendance where player_id = (u||1)::uuid;
perform private.refresh_channel_posts();
perform pg_temp.t('nobody is a regular: posted at the regulars'' time', 'postgres', format(cnt,2), '1 0');
perform pg_temp.t('title = campaign: named once; one seat', 'postgres', 'select body from private.channel_posts where session_id = '''||b||'''', '**Signup is open to everyone: "ZZ \\*CP\\*"**'||chr(10)||'___, %'||chr(10)||'1 of 1 seat left%');
update private.channel_posts set sent_body = body, discord_message_id = '556' where session_id = b;
update public.sessions set starts_at = now() - interval '1 minute', ends_at = now() + interval '3 hours', general_open_at = now() - interval '1 hour', priority_open_at = now() - interval '2 hours' where id = b;
update private.channel_posts set game_date = (now() at time zone 'America/Chicago')::date where session_id = b;
perform private.refresh_channel_posts();
perform pg_temp.t('started: signup closed', 'postgres', 'select body from private.channel_posts where session_id = '''||b||'''', '**Signup is closed: %');
delete from private.settings where key = 'discord_channel_id';
delete from private.channel_posts where session_id = b;
update public.sessions set starts_at = now() + interval '4 days', ends_at = now() + interval '4 days 3 hours', general_open_at = now() - interval '1 hour', priority_open_at = now() - interval '2 hours' where id = b;
perform private.refresh_channel_posts();
insert into private.settings(key, value) values ('discord_channel_id', '77');
perform private.refresh_channel_posts();
perform pg_temp.t('opened while no channel was set: never posted', 'postgres', format(cnt,2), '1 1');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

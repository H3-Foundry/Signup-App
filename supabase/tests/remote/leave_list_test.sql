-- Small fixes of 2026-12-31 (migration 20261231220000_leave_list_fixes): test
-- for a hosted Supabase project (dev only). Everything rolls back, and the
-- "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Cast: 1..3 players, 5 DM of A, 6 admin. Not covered here, because it takes
-- two connections: a block that waits for a move.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000f4';   -- + 1..6: accounts
  h text := 'f3000000-0000-4000-8000-0000000000e';   -- + 1..3: characters
  a uuid := 'f2000000-0000-4000-8000-0000000000e1';  -- campaigns
  b uuid := 'f2000000-0000-4000-8000-0000000000e2';
  ve uuid := 'f0000000-0000-4000-8000-0000000000e1';
  tb text := 'f1000000-0000-4000-8000-0000000000e';  -- + 1..4: tables
  s text := 'f4000000-0000-4000-8000-0000000000e';   -- + 1..4: sessions
  paused uuid;
  running uuid;
  held text;
  heard text;
  later text;
  body text;
begin
  held := 'select coalesce(string_agg(state::text, '' '' order by created_at), ''none'') from public.discord_messages where kind = ''character_moved'' and profile_id = ''' || u || '2''';
  heard := 'select count(*)::text from public.discord_messages where kind = ''waitlist_open_seat'' and profile_id = ''' || u || '2''';
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g = p_expect);
end $f$$cf$;
  -- Runs a statement as somebody, and returns its value or the error.
  execute $cf$create function pg_temp.act(p_user text, p_sql text) returns text language plpgsql as $f$
declare g text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  return g;
end $f$$cf$;

-- ---- fixtures (as postgres) --------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-ll'||g||'@example.invalid', jsonb_build_object('full_name','zz_ll_'||g,'provider_id','978'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set role = 'dm' where id = (u||5)::uuid;
update public.profiles set role = 'admin' where id = (u||6)::uuid;
update public.profiles set waitlist_overnight = true, waitlist_auto_seat = false where id::text like u||'_';
insert into public.venues(id, name, timezone) values (ve, 'ZZ LL Hall', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select (tb||g)::uuid, ve, 'ZZ T'||g from generate_series(1,4) g;
insert into public.campaigns(id, name, type_id) select a, 'ZZ LL A', id from public.campaign_types where key = 'ongoing';
insert into public.campaigns(id, name, type_id) select b, 'ZZ LL B', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (a, (u||5)::uuid);
insert into public.characters(id, owner_id, name, campaign_id) select (h||g)::uuid, (u||g)::uuid, 'LL'||g, a from generate_series(1,3) g;
select status_id into running from public.campaigns where id = a;
select id into paused from public.campaign_statuses where not allows_signups order by sort_order limit 1;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  ((s||1)::uuid, a, 'ZZ One', ve, (tb||1)::uuid, null, now() + interval '30 minutes', now() + interval '4 hours', 1, 'published', '2025-01-01', '2025-01-01'),
  ((s||2)::uuid, a, 'ZZ Two', ve, (tb||2)::uuid, null, now() + interval '10 days', now() + interval '10 days 3 hours', 2, 'published', '2025-01-01', '2025-01-01'),
  ((s||3)::uuid, a, 'ZZ Three', ve, (tb||3)::uuid, null, now() + interval '12 days', now() + interval '12 days 3 hours', 2, 'published', '2025-01-01', '2025-01-01'),
  ((s||4)::uuid, a, 'ZZ Past', ve, (tb||4)::uuid, (u||5)::uuid, now() - interval '5 days', now() - interval '4 days 20 hours', 2, 'published', '2025-01-01', '2025-01-01');

-- ---- 1. a paused campaign in the last hour
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank)
  values ((s||1)::uuid, (u||2)::uuid, (h||2)::uuid, 'waitlist', 1);
update public.campaigns set status_id = paused where id = a;
delete from private.waitlist_announcements where session_id = (s||1)::uuid;
delete from public.discord_messages where profile_id::text like u||'_';
perform private.advance_waitlist((s||1)::uuid);
perform pg_temp.t('paused: the open seat isn''t announced', heard, '0');
update public.campaigns set status_id = running where id = a;
perform private.advance_waitlist((s||1)::uuid);
perform pg_temp.t('resumed: now it is', heard, '1');
perform private.advance_waitlist((s||1)::uuid);
perform pg_temp.t('and only once', heard, '1');

-- ---- 5. a held message is written again when it goes out
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank) values
  ((s||2)::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||3)::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||2)::uuid, (u||3)::uuid, (h||3)::uuid, 'waitlist', null, 1);
delete from public.discord_messages where profile_id::text like u||'_';
update public.sessions set starts_at = now() + interval '12 days', ends_at = now() + interval '12 days 3 hours' where id = (s||2)::uuid;
body := 'select case when body like ''%two games at once%'' then ''clash'' when body like ''%You still have your seat%'' then ''seat'' when body like ''%still on the waitlist%'' then ''waitlist'' else ''?'' end || case when body like ''%rescheduled%Old time%'' then '' moved'' else '''' end from public.discord_messages where kind = ''session_moved'' and state <> ''expired'' and profile_id = ''' || u;
perform pg_temp.t('1 is told about two games at once', body||'1''', 'clash moved');
perform pg_temp.t('3 is told they''re on the waitlist', body||'3''', 'waitlist moved');
update public.discord_messages set next_attempt_at = now() + interval '9 hours' where kind = 'session_moved' and profile_id::text like u||'_';
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = (s||3)::uuid and player_id = (u||1)::uuid;
update public.signups set status = 'confirmed', confirmed_at = now(), waitlist_rank = null where session_id = (s||2)::uuid and player_id = (u||3)::uuid;
update public.discord_messages set next_attempt_at = now() where kind = 'session_moved' and profile_id::text like u||'_';
perform count(*) from public.claim_discord_messages(50);
perform pg_temp.t('1 gave up the other game: no more clash', body||'1''', 'seat moved');
perform pg_temp.t('3 has a seat by now', body||'3''', 'seat moved');
perform pg_temp.t('players can''t call the text function',
  $q$select has_function_privilege('authenticated', 'private.schedule_message_body(uuid)', 'execute')::text$q$, 'false');

-- ---- 2. the player undoes a DM's move
delete from public.signups where player_id = (u||2)::uuid;
perform pg_temp.t('the DM moves 2''s character', format('select pg_temp.act(%L, %L)', u||5, format('select public.move_character(%L, %L)::text', h||2, b)), '');
perform pg_temp.t('a message waits', held, 'pending');
perform pg_temp.t('2 moves it back', format('select pg_temp.act(%L, %L)', u||2, format('select public.move_character(%L, %L)::text', h||2, a)), '');
perform pg_temp.t('the message is dropped', held, 'expired');

-- ---- 4. blocking
perform pg_temp.t('the DM can block in their own campaign', format('select pg_temp.act(%L, %L)', u||5, format('select dm_blocked::text from public.set_character_dm_block(%L, true)', h||2)), 'true');
perform pg_temp.t('and unblock', format('select pg_temp.act(%L, %L)', u||5, format('select dm_blocked::text from public.set_character_dm_block(%L, false)', h||2)), 'false');

-- ---- 3. a started session moved to a later time
later := 'update public.sessions set starts_at = now() + interval ''6 days'', ends_at = now() + interval ''6 days 3 hours'' where id = %L returning status::text';
update public.sessions set starts_at = now() - interval '1 hour', ends_at = now() + interval '2 hours' where id = (s||4)::uuid;
update public.profiles set role = 'player' where id = (u||5)::uuid;
perform pg_temp.t('refused while its DM is a player', format('select pg_temp.act(%L, %L)', u||6, format(later, s||4)), 'ERR: NO_VALID_DM');
perform pg_temp.t('its other details can still be saved', format('select pg_temp.act(%L, %L)', u||6,
  format('update public.sessions set title = ''ZZ Past 2'' where id = %L returning title', s||4)), 'ZZ Past 2');
update public.profiles set role = 'dm' where id = (u||5)::uuid;
perform pg_temp.t('allowed with a valid DM', format('select pg_temp.act(%L, %L)', u||6, format(later, s||4)), 'published');

-- ---- 6. ended sessions stay in the past
update public.sessions set starts_at = now() - interval '5 days', ends_at = now() - interval '4 days 20 hours' where id = (s||4)::uuid;
perform pg_temp.t('an ended session can''t move to a future date', format('select pg_temp.act(%L, %L)', u||5, format(later, s||4)), 'ERR: SESSION_ENDED');
perform pg_temp.t('its date in the past can be corrected', format('select pg_temp.act(%L, %L)', u||5,
  format('update public.sessions set starts_at = starts_at - interval ''1 day'', ends_at = ends_at - interval ''1 day'' where id = %L returning status::text', s||4)), 'published');
update public.sessions set status = 'cancelled' where id = (s||4)::uuid;
perform pg_temp.t('nor when it was cancelled', format('select pg_temp.act(%L, %L)', u||5, format(later, s||4)), 'ERR: SESSION_ENDED');
update public.sessions set status = 'draft' where id = (s||4)::uuid;
perform pg_temp.t('a draft can move', format('select pg_temp.act(%L, %L)', u||5, format(later, s||4)), 'draft');
perform pg_temp.t('an upcoming game with players can''t move to the past', format('select pg_temp.act(%L, %L)', u||5,
  format('update public.sessions set starts_at = now() - interval ''20 days'', ends_at = now() - interval ''19 days 20 hours'' where id = %L returning status::text', s||2)), 'ERR: DATE_PASSED');
perform pg_temp.t('without players it can', format('select pg_temp.act(%L, %L)', u||5,
  format('update public.sessions set starts_at = now() - interval ''20 days'', ends_at = now() - interval ''19 days 20 hours'' where id = %L returning status::text', s||3)), 'published');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

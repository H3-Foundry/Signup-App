-- Attendance from before the app: test for a hosted Supabase project (dev only).
-- Same shape as attendance_test.sql: everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261226170000_attendance_history.
-- Cast: A admin; D DM of campaign C; P1 and P2 players with accounts. History
-- players H1 (P1's username), H2 (P3's username, no account at first),
-- H3 (no username).
do $do$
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
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000009b1','zz-hi1@example.invalid','{"full_name":"zz_hi_a","provider_id":"9601"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009b2','zz-hi2@example.invalid','{"full_name":"zz_hi_d","provider_id":"9602"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009b3','zz-hi3@example.invalid','{"full_name":"ZZ_hi_p1","provider_id":"9603"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000009b4','zz-hi4@example.invalid','{"full_name":"zz_hi_p2","provider_id":"9604"}','{"provider":"discord"}');
update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000009b1';
update public.profiles set role = 'dm' where id = '00000000-0000-4000-8000-0000000009b2';
insert into public.venues(id, name, timezone) values ('90000000-0000-4000-8000-0000000000b1', 'ZZ History Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-0000000000b1','90000000-0000-4000-8000-0000000000b1','ZZ T1');
insert into public.campaigns(id, name, type_id) select '92000000-0000-4000-8000-0000000000b1', 'ZZ History C', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values ('92000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b2');
insert into public.characters(id, owner_id, name, campaign_id) values ('93000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3','ZZ HI 1','92000000-0000-4000-8000-0000000000b1');
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status) values
 ('94000000-0000-4000-8000-0000000000b0','92000000-0000-4000-8000-0000000000b1','ZZ H0','90000000-0000-4000-8000-0000000000b1','91000000-0000-4000-8000-0000000000b1','2025-08-03 17:00 America/Chicago','2025-08-03 21:00 America/Chicago',4,'published'),
 ('94000000-0000-4000-8000-0000000000b1','92000000-0000-4000-8000-0000000000b1','ZZ H1','90000000-0000-4000-8000-0000000000b1','91000000-0000-4000-8000-0000000000b1','2031-03-09 17:00 America/Chicago','2031-03-09 21:00 America/Chicago',4,'published');
-- four past game days: H1 came to 1 2 3, H2 to 2 3 4, H3 to all
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-0000000000b'||g)::uuid, '92000000-0000-4000-8000-0000000000b1', date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.history_players(id, source_name, discord_username) values
 ('96000000-0000-4000-8000-000000000001','ZZ Sheet One','zz_hi_p1'), ('96000000-0000-4000-8000-000000000002','ZZ Sheet Two','zz_hi_p3'), ('96000000-0000-4000-8000-000000000003','ZZ Sheet Three',null);
insert into public.attendance_history(sheet_id, history_player_id)
  select ('95000000-0000-4000-8000-0000000000b'||x.g)::uuid, ('96000000-0000-4000-8000-00000000000'||x.h)::uuid
  from (values (1,1),(2,1),(3,1),(2,2),(3,2),(4,2),(1,3),(2,3),(3,3),(4,3)) x(g,h);

-- ---- before anyone is linked
perform pg_temp.t('P1 has nothing yet', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3')$$, '3/4 days 4 came 0');
update public.history_players set discord_username = null where id in ('96000000-0000-4000-8000-000000000001','96000000-0000-4000-8000-000000000002');
perform pg_temp.t('only people without a username qualify: counts as nobody', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3')$$, '3/4 days 4 came 0 nobody');
update public.history_players set discord_username = 'zz_hi_p1' where id = '96000000-0000-4000-8000-000000000001';
update public.history_players set discord_username = 'zz_hi_p3' where id = '96000000-0000-4000-8000-000000000002';

-- ---- who can read and link
perform pg_temp.t('admin reads the names', '00000000-0000-4000-8000-0000000009b1', $$select (select count(*) from public.history_players where source_name like 'ZZ Sheet%')||' '||(select count(*) from public.attendance_history where sheet_id::text like '95000000-0000-4000-8000-0000000000b_')$$, '3 10');
perform pg_temp.t('the DM reads none', '00000000-0000-4000-8000-0000000009b2', $$select (select count(*) from public.history_players where source_name like 'ZZ Sheet%')||' '||(select count(*) from public.attendance_history where sheet_id::text like '95000000-0000-4000-8000-0000000000b_')$$, '0 0');
perform pg_temp.t('a player reads none', '00000000-0000-4000-8000-0000000009b3', $$select (select count(*) from public.history_players where source_name like 'ZZ Sheet%')||' '||(select count(*) from public.attendance_history where sheet_id::text like '95000000-0000-4000-8000-0000000000b_')$$, '0 0');
perform pg_temp.t('anon cannot read', 'anon', $$select (select count(*) from public.history_players where source_name like 'ZZ Sheet%')||' '||(select count(*) from public.attendance_history where sheet_id::text like '95000000-0000-4000-8000-0000000000b_')$$, 'ERR: permission denied%');
perform pg_temp.t('admin cannot write directly', '00000000-0000-4000-8000-0000000009b1', $$update public.history_players set source_name = 'x' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('a DM cannot link', '00000000-0000-4000-8000-0000000009b2', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009b4')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('a player cannot link', '00000000-0000-4000-8000-0000000009b3', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009b3')::text$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot link', 'anon', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009b4')::text$$, 'ERR: permission denied%');
perform pg_temp.t('app users cannot run the matching', '00000000-0000-4000-8000-0000000009b1', $$select private.match_history_players(null)::text$$, 'ERR: permission denied%');
perform pg_temp.t('history is not on the public board', 'anon', $$select count(*)::text from public.session_board where campaign_id = '92000000-0000-4000-8000-0000000000b1' and starts_at < '2025-08-01'$$, '0');

-- ---- matching by Discord username
perform pg_temp.t('matching links P1 only, whatever the capitals', 'postgres', $$select private.match_history_players('00000000-0000-4000-8000-0000000009b3')::text$$, '1');
perform pg_temp.t('P1 is a regular from history', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('matching again changes nothing', 'postgres', $$select private.match_history_players('00000000-0000-4000-8000-0000000009b3')::text$$, '0');
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values ('00000000-0000-4000-8000-0000000009b5','zz-hi5@example.invalid','{"full_name":"zz_hi_p3","provider_id":"9605"}','{"provider":"discord"}');
perform pg_temp.t('P3 is linked at first login', 'postgres', $$select right(profile_id::text,1)||' '||(linked_by is null) from public.history_players where id = '96000000-0000-4000-8000-000000000002'$$, '5 true');
perform pg_temp.t('and is a regular at once', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b5')$$, '3/4 days 4 came 3 regular');

-- ---- linking by hand
perform pg_temp.t('admin links H3 to P2', '00000000-0000-4000-8000-0000000009b1', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009b4')::text$$, 'ok');
perform pg_temp.t('P2 came to all four', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b4')$$, '3/4 days 4 came 4 regular');
perform pg_temp.t('stamped with the admin', 'postgres', $$select right(linked_by::text,1) from public.history_players where id = '96000000-0000-4000-8000-000000000003'$$, '1');
perform pg_temp.t('unknown account', '00000000-0000-4000-8000-0000000009b1', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009bf')::text$$, 'ERR: PLAYER_NOT_FOUND');
perform pg_temp.t('unknown history player', '00000000-0000-4000-8000-0000000009b1', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000009', '00000000-0000-4000-8000-0000000009b4')::text$$, 'ERR: HISTORY_PLAYER_NOT_FOUND');
perform pg_temp.t('two old names, one player: a day counts once', '00000000-0000-4000-8000-0000000009b1', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000009b3')::text$$, 'ok');
perform pg_temp.t('P1 has both names', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3')$$, '3/4 days 4 came 4 regular');
perform pg_temp.t('P2 lost it when it moved', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b4')$$, '3/4 days 4 came 0');
perform pg_temp.t('admin undoes P1', '00000000-0000-4000-8000-0000000009b1', $$select 'ok' || public.link_history_player('96000000-0000-4000-8000-000000000001', null)::text$$, 'ok');
perform pg_temp.t('an undone link does not come back', 'postgres', $$select private.match_history_players('00000000-0000-4000-8000-0000000009b3')::text$$, '0');

-- ---- together with attendance entered in the app
perform pg_temp.t('D marks a session: P1 came', '00000000-0000-4000-8000-0000000009b2', $$select 'ok' || public.save_attendance('94000000-0000-4000-8000-0000000000b0', array['00000000-0000-4000-8000-0000000009b3']::uuid[], array[]::uuid[])::text$$, 'ok');
perform pg_temp.t('history and app days add up', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b3')$$, '3/4 days 4 came 4 regular');
perform pg_temp.t('P3 lost a day to the new one', 'postgres', $$select rule_n||'/'||rule_m||' days '||days_counted||' came '||days_attended||case when is_regular then ' regular' else '' end||case when nobody_qualifies then ' nobody' else '' end from private.regular_status('94000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-0000000009b5')$$, '3/4 days 4 came 3 regular');
perform pg_temp.t('the attendance page still lists who has a character', '00000000-0000-4000-8000-0000000009b2', $$select count(*)::text from public.attendance_list('94000000-0000-4000-8000-0000000000b0')$$, '1');
delete from auth.users where id = '00000000-0000-4000-8000-0000000009b5';
perform pg_temp.t('a deleted account leaves the history, unlinked', 'postgres', $$select (profile_id is null)::text||' '||(select count(*) from public.attendance_history where history_player_id = hp.id) from public.history_players hp where id = '96000000-0000-4000-8000-000000000002'$$, 'true 3');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

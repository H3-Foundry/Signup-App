-- A DM's list of regulars: test for a hosted Supabase project (dev only).
-- Same shape as hand_over_test.sql: everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migration 20261231200000_dm_regulars_list.
-- Cast: 1 runs A; 2 a DM elsewhere; 3 regular by attendance; 4, 5 have a
-- character in A; 6, 7 don't; 8 archived; 9 an admin.
-- Sessions of A: a1 (in the regulars' window), a2 (the same, 20 days later),
-- a history of 4 days that only 3 came to.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000af';   -- + 1..9: accounts
  k text := 'c2000000-0000-4000-8000-0000000000e';   -- + a: campaign
  s text := 'c4000000-0000-4000-8000-0000000000';    -- + a1, a2: sessions
  h text := 'c3000000-0000-4000-8000-0000000000e';   -- + 3..5: characters
  ve uuid := 'c0000000-0000-4000-8000-0000000000e1';
  today date := (now() at time zone 'America/Chicago')::date;
  lst text; cand text; add_ text; rem text; endd text; st text; claim text;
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
  select (u||g)::uuid, 'zz-rl'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_rl_'||g,'provider_id','974'||g,'custom_claims',jsonb_build_object('global_name','ZZ Rl '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,9) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
update public.profiles set archived_at = now() where id = (u||8)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Rl Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('c1000000-0000-4000-8000-0000000000e1', ve, 'ZZ T1');
insert into public.campaigns(id, name, type_id)
  values ((k||'a')::uuid, 'ZZ Rl A', (select id from public.campaign_types where key = 'ongoing'));
insert into public.campaign_staff(campaign_id, profile_id) values ((k||'a')::uuid, (u||1)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ZZ Ch'||g, (k||'a')::uuid from generate_series(3,5) g;
insert into public.sessions(id, campaign_id, dm_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.id)::uuid, (k||'a')::uuid, (u||1)::uuid, 'ZZ '||x.id, ve, 'c1000000-0000-4000-8000-0000000000e1',
         now() + x.d * interval '1 day', now() + x.d * interval '1 day' + interval '3 hours', 4, 'published',
         now() - interval '1 day', now() + x.d * interval '1 day' - interval '1 hour'
  from (values ('a1',2), ('a2',22)) x(id,d);
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('c5000000-0000-4000-8000-0000000000e'||g)::uuid, (k||'a')::uuid, today - 7*g from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('c5000000-0000-4000-8000-0000000000e'||g)::uuid, (u||3)::uuid, true from generate_series(1,4) g;

lst   := 'select coalesce(string_agg(right(display_name,1)||coalesce('' ''||characters,'''')||coalesce('' ''||(ends_on - '''||today||'''::date),'''')||case when ended then '' ended'' else '''' end, '', ''), ''none'') from public.list_campaign_regulars('''||k||'a'')';
cand  := 'select coalesce(string_agg(right(display_name,1)||case when characters is null then ''-'' else ''+'' end, '' ''), ''none'') from public.list_regular_candidates('''||k||'a'') where display_name like ''ZZ Rl %''';
add_  := 'select public.add_campaign_regular('''||k||'a'', '''||u||'%s'', '''||today||'''::date + %s)::text';
rem   := 'select public.remove_campaign_regular('''||k||'a'', '''||u||'%s'')::text';
endd  := 'select public.set_regular_end('''||k||'a'', '''||u||'%s'', '''||today||'''::date + %s)::text';
st    := 'select string_agg(g||case when x.is_regular then ''R'' else ''-'' end||case when x.nobody_qualifies then ''!'' else '''' end, '' '' order by g) from generate_series(3,6) g cross join lateral private.regular_status('''||s||'%s'', ('''||u||'''||g)::uuid) x';
claim := 'select public.claim_seat('''||s||'a1'', '''||h||'%s'')::text';

-- ---- who may
perform pg_temp.t('another DM can''t read the list', u||2, lst, 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or the candidates', u||2, cand, 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or add', u||2, format(add_, 4, 'null::int'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or change a last day', u||2, format(endd, 4, 5), 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or remove', u||2, format(rem, 4), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a player can''t add themselves', u||4, format(add_, 4, 'null::int'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon', 'anon', lst, 'ERR: permission denied%');
perform pg_temp.t('the table itself is closed', u||1, 'select count(*)::text from public.campaign_regulars', 'ERR: permission denied%');
perform pg_temp.t('...to admins too', u||9, 'insert into public.campaign_regulars(campaign_id, player_id) values ('''||k||'a'','''||u||'4'')', 'ERR: permission denied%');
perform pg_temp.t('unknown campaign', u||9, replace(lst, k||'a', k||'f'), 'ERR: CAMPAIGN_NOT_FOUND');

-- ---- nobody listed: attendance, as before
perform pg_temp.t('empty list', u||1, lst, 'none');
perform pg_temp.t('candidates: with a character first, no archived', u||1, cand, '3+ 4+ 5+ 1- 2- 6- 7- 9-');
perform pg_temp.t('attendance decides', 'postgres', format(st, 'a1'), '3R 4- 5- 6-');
perform pg_temp.t('4 has to wait', u||4, format(claim, 4), 'ERR: SIGNUPS_NOT_OPEN_YET');

-- ---- a list replaces attendance
perform pg_temp.t('the DM adds 4', u||1, format(add_, 4, 'null::int'), '');
perform pg_temp.t('an admin adds 6, no character', u||9, format(add_, 6, 10), '');
perform pg_temp.t('the list', u||1, lst, '4 ZZ Ch4, 6 10');
perform pg_temp.t('they left the candidates', u||1, cand, '3+ 5+ 1- 2- 7- 9-');
perform pg_temp.t('only the listed are regulars', 'postgres', format(st, 'a1'), '3- 4R 5- 6R');
perform pg_temp.t('6''s last day is before a2', 'postgres', format(st, 'a2'), '3- 4R 5- 6-');
perform pg_temp.t('3 now has to wait', u||3, format(claim, 3), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('4''s card says regular', u||4, 'select early from public.my_signup_openings(array['''||s||'a1''::uuid])', 'regular');
perform pg_temp.t('3''s card says nothing', u||3, 'select coalesce(early,''none'') from public.my_signup_openings(array['''||s||'a1''::uuid])', 'none');
perform pg_temp.t('4 signs up early', u||4, 'select ('||substr(format(claim, 4), 8)||' is not null)::text', 'true');
perform pg_temp.t('not open to everyone', 'postgres', 'select private.open_to_everyone(x)::text from public.sessions x where id = '''||s||'a1''', 'false');

-- ---- last days
perform pg_temp.t('a past last day', u||1, format(endd, 4, -1), 'ERR: REGULAR_END_PAST');
perform pg_temp.t('...also when adding', u||1, format(add_, 5, -1), 'ERR: REGULAR_END_PAST');
perform pg_temp.t('today is fine', u||1, format(endd, 4, 0), '');
perform pg_temp.t('someone not listed', u||1, format(endd, 5, 3), 'ERR: REGULAR_NOT_LISTED');
perform pg_temp.t('the game day itself counts', u||1, format(endd, 6, 2), '');
perform pg_temp.t('...so 6 is one for a1', 'postgres', format(st, 'a1'), '3- 4- 5- 6R');
perform pg_temp.t('all ended by a2: attendance again', 'postgres', format(st, 'a2'), '3R 4- 5- 6-');
perform pg_temp.t('4 keeps the seat', 'postgres', 'select status::text from public.signups where player_id = '''||u||'4''', 'confirmed');
update public.campaign_regulars set ends_on = today - 1 where player_id = (u||4)::uuid;
perform pg_temp.t('shown as ended', u||1, lst, '4 ZZ Ch4 -1 ended, 6 2');
perform pg_temp.t('adding again renews it', u||1, format(add_, 4, 'null::int'), '');
perform pg_temp.t('...without a last day', u||1, lst, '4 ZZ Ch4, 6 2');

-- ---- bans and archiving
perform pg_temp.t('remove 4', u||1, format(rem, 4), '');
perform pg_temp.t('removing twice is fine', u||1, format(rem, 4), '');
perform pg_temp.t('ban 6 from A', u||1, 'select (public.ban_player('''||u||'6'', ''campaign'', '''||k||'a'', null) is not null)::text', '%');
perform pg_temp.t('6 isn''t shown', u||1, lst, 'none');
perform pg_temp.t('...or offered', u||1, cand, '3+ 4+ 5+ 1- 2- 7- 9-');
perform pg_temp.t('...or counted: attendance decides', 'postgres', format(st, 'a1'), '3R 4- 5- 6-');
perform pg_temp.t('...and can''t be added', u||1, format(add_, 6, 'null::int'), 'ERR: REGULAR_NOT_AVAILABLE');
insert into public.bans(player_id, player_name, scope, dm_id, set_by) values ((u||7)::uuid, 'x', 'all_of_dm', (u||1)::uuid, (u||1)::uuid),
  ((u||5)::uuid, 'x', 'global', null, (u||9)::uuid), ((u||4)::uuid, 'x', 'all_of_dm', (u||2)::uuid, (u||2)::uuid);
perform pg_temp.t('all-of-this-DM and global bans too, not another DM''s', u||1, cand, '3+ 4+ 1- 2- 9-');
perform pg_temp.t('archived can''t be added', u||1, format(add_, 8, 'null::int'), 'ERR: REGULAR_NOT_AVAILABLE');
perform pg_temp.t('unknown player', u||1, replace(format(add_, 1, 'null::int'), u||'1', u||'0'), 'ERR: REGULAR_NOT_AVAILABLE');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

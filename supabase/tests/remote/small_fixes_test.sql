-- Length limits and titles in Discord messages: test for a hosted Supabase
-- project (dev only). Same shape as signup_notes_test.sql: everything rolls back,
-- and the "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations 20261230040000 and 20261230050000.
-- 1 is an admin, 2 the campaign's DM, 3 to 5 players. Two sessions at the same
-- time, one seat each, with formatting characters in their titles.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000e1';   -- + 1..5: accounts
  h text := 'e3000000-0000-4000-8000-00000000000';   -- + 3..5: characters
  k uuid := 'e2000000-0000-4000-8000-000000000001';
  ve uuid := 'e0000000-0000-4000-8000-000000000001';
  ta text := 'e1000000-0000-4000-8000-00000000000';  -- + 1, 2: tables
  s1 text := 'e4000000-0000-4000-8000-000000000001';
  s2 text := 'e4000000-0000-4000-8000-000000000002';
  claim text; v_len text;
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
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-sf'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_sf_'||g,'provider_id','977'||g,'custom_claims',jsonb_build_object('global_name','ZZ Sf '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,5) g;
update public.profiles set role = 'admin' where id = (u||1)::uuid;
update public.profiles set role = 'dm' where id = (u||2)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Sf Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select (ta||g)::uuid, ve, 'ZZ T'||g from generate_series(1,2) g;
insert into public.campaigns(id, name, type_id) select k, 'ZZ Sf', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (k, (u||2)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'SF'||g, k from generate_series(3,5) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  (s1::uuid, k, 'ZZ *One* [a](b)', ve, (ta||1)::uuid, (u||2)::uuid, '2031-09-07 17:00 America/Chicago', '2031-09-07 21:00 America/Chicago', 1, 'published', '2025-01-01', '2025-01-01'),
  (s2::uuid, k, 'ZZ _Two_', ve, (ta||2)::uuid, (u||2)::uuid, '2031-09-07 17:00 America/Chicago', '2031-09-07 21:00 America/Chicago', 2, 'published', '2025-01-01', '2025-01-01');

claim := 'select status::text from public.claim_seat(''%s'', '''||h||'%s'')';
v_len := 'ERR: new row for relation "%s" violates check constraint "%s"%%';

-- ---- length limits -------------------------------------------------------------
perform pg_temp.t('species of 64 accepted', u||3, 'update public.characters set species = repeat(''x'',64) where id = '''||h||3||''' returning length(species)::text', '64');
perform pg_temp.t('species of 65 refused', u||3, 'update public.characters set species = repeat(''x'',65) where id = '''||h||3||''' returning 1', format(v_len, 'characters', 'characters_species_length'));
perform pg_temp.t('new character, species of 65 refused', u||3, 'insert into public.characters(name, species) values (''ZZ'', repeat(''x'',65)) returning 1', format(v_len, 'characters', 'characters_species_length'));
perform pg_temp.t('no species is fine', u||3, 'update public.characters set species = null where id = '''||h||3||''' returning ''ok''', 'ok');
perform pg_temp.t('character name padded with spaces refused', u||3, 'update public.characters set name = ''x''||repeat('' '',64) where id = '''||h||3||''' returning 1', format(v_len, 'characters', 'characters_name_length'));
perform pg_temp.t('class name padded with spaces refused', u||3, 'insert into public.character_classes(character_id, class_name, class_level, position) values ('''||h||3||''', ''x''||repeat('' '',40), 1, 1) returning 1', format(v_len, 'character_classes', 'character_classes_name_length'));
perform pg_temp.t('display name padded with spaces refused', u||3, 'update public.profiles set display_name = ''x''||repeat('' '',64) where id = '''||u||3||''' returning 1', format(v_len, 'profiles', 'profiles_display_name_length'));
perform pg_temp.t('venue name of 80 accepted', u||1, 'update public.venues set name = repeat(''x'',80) where id = '''||ve||''' returning length(name)::text', '80');
perform pg_temp.t('venue name of 81 refused', u||1, 'update public.venues set name = repeat(''x'',81) where id = '''||ve||''' returning 1', format(v_len, 'venues', 'venues_name_length'));
perform pg_temp.t('venue address of 201 refused', u||1, 'update public.venues set address = repeat(''x'',201) where id = '''||ve||''' returning 1', format(v_len, 'venues', 'venues_address_length'));
perform pg_temp.t('table name of 41 refused', u||1, 'update public.game_tables set name = repeat(''x'',41) where id = '''||ta||1||''' returning 1', format(v_len, 'game_tables', 'game_tables_name_length'));
perform pg_temp.t('session title padded with spaces refused', u||2, 'update public.sessions set title = ''x''||repeat('' '',120) where id = '''||s1||''' returning 1', format(v_len, 'sessions', 'sessions_title_padding'));
perform pg_temp.t('campaign name padded with spaces refused', u||2, 'update public.campaigns set name = ''x''||repeat('' '',80) where id = '''||k||''' returning 1', format(v_len, 'campaigns', 'campaigns_name_padding'));

-- ---- titles as typed -------------------------------------------------------------
perform pg_temp.t('3 takes the seat in One', u||3, format(claim, s1, 3), 'confirmed');
perform pg_temp.t('4 has a seat in Two', u||4, format(claim, s2, 4), 'confirmed');
perform pg_temp.t('5 has a seat in Two', u||5, format(claim, s2, 5), 'confirmed');
perform pg_temp.t('4 waits for One', u||4, 'select status::text from public.join_waitlist('''||s1||''', '''||h||4||''')', 'waitlist');
perform pg_temp.t('3 cancels', u||3, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid()))', 'cancelled');
insert into r(name, expect, got, ok)
  select 'offer: both titles as typed', '', x.b,
         strpos(x.b, 'in "ZZ \*One\* \[a\]\(b\)" (') > 0 and strpos(x.b, 'a seat in "ZZ \_Two\_" at that time') > 0
  from (select m.body as b from public.discord_messages m where m.profile_id = (u||4)::uuid and m.kind = 'waitlist_offer') x;
perform pg_temp.t('the DM lowers the cap of Two', u||2, 'select public.lower_seat_cap('''||s2||''', 1, (select array_agg(p.signup_id) from public.preview_lower_seat_cap('''||s2||''', 1) p))::text', '1');
insert into r(name, expect, got, ok)
  select 'seat moved: title as typed', '', x.b, strpos(x.b, 'seats in "ZZ \_Two\_" (') > 0
  from (select m.body as b from public.discord_messages m where m.kind = 'seat_moved' and m.profile_id in ((u||4)::uuid, (u||5)::uuid)) x;
perform private.send_signup_messages();
insert into r(name, expect, got, ok)
  select 'signup is open: title as typed', '2', count(*)::text, count(*) = 2
  from public.discord_messages m where m.profile_id = (u||2)::uuid and m.kind = 'signup_dm'
    and (strpos(m.body, 'session "ZZ \*One\* \[a\]\(b\)" (') > 0 or strpos(m.body, 'session "ZZ \_Two\_" (') > 0);

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

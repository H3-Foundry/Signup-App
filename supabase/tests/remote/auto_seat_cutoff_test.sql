-- Automatic seating in the last minutes before the cutoff, when it's too late
-- for an offer (migration 20261231060000_auto_seat_until_cutoff): test for a
-- hosted Supabase project (dev only). Everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Cast: 1 has the seat; 2 (setting off), 3 and 4 (on) wait in that order; 5 (on) later.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000f2';   -- + 1..5: accounts
  h text := 'f3000000-0000-4000-8000-0000000000d';   -- + 1..5: characters
  k uuid := 'f2000000-0000-4000-8000-0000000000d1';
  ve uuid := 'f0000000-0000-4000-8000-0000000000d1';
  tb uuid := 'f1000000-0000-4000-8000-0000000000d1';
  s uuid := 'f4000000-0000-4000-8000-0000000000d1';
  who text := 'select coalesce(string_agg(right(player_id::text,1)||'':''||status, '' '' order by player_id), ''none'') from public.signups where status <> ''cancelled''';
  told text := 'select coalesce(string_agg(right(profile_id::text,1)||'':''||kind, '' '' order by profile_id, kind), ''none'') from public.discord_messages where state = ''pending'' and kind like ''waitlist%''';
begin
  who := who || ' and session_id = ''' || s || '''';
  told := told || ' and profile_id::text like ''' || u || '_''';
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g = p_expect);
end $f$$cf$;
  -- The player gives up their seat, as themselves.
  execute $cf$create function pg_temp.cancel(p_player uuid, p_session uuid) returns void language plpgsql as $f$
declare v uuid := (select id from public.signups where player_id = p_player and session_id = p_session and status <> 'cancelled');
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_player, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  perform public.cancel_signup(v);
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end $f$$cf$;

-- ---- fixtures (as postgres) --------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-as'||g||'@example.invalid', jsonb_build_object('full_name','zz_as_'||g,'provider_id','977'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,5) g;
update public.profiles set waitlist_auto_seat = true where id in ((u||3)::uuid, (u||4)::uuid, (u||5)::uuid);
insert into public.venues(id, name, timezone) values (ve, 'ZZ As Hall', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values (tb, ve, 'ZZ T1');
insert into public.campaigns(id, name, type_id) select k, 'ZZ As', id from public.campaign_types where key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id) select (h||g)::uuid, (u||g)::uuid, 'AS'||g, k from generate_series(1,5) g;
-- 3 minutes before the cutoff, which is an hour before the game.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  values (s, k, 'ZZ As', ve, tb, now() + interval '63 minutes', now() + interval '4 hours', 1, 'published', '2025-01-01', '2025-01-01');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank)
  select s, (u||g)::uuid, (h||g)::uuid, case when g = 1 then 'confirmed' else 'waitlist' end::public.signup_status,
         case when g = 1 then now() end, case when g > 1 then g - 1 end from generate_series(1,4) g;

-- ---- 3 minutes before the cutoff
perform pg_temp.cancel((u||1)::uuid, s);
perform pg_temp.t('3 is seated: first in line with the setting on', who, '2:waitlist 3:confirmed 4:waitlist');
perform pg_temp.t('3 is told, and nobody hears of an open seat', told, '3:waitlist_seated');
update public.characters set active = false where id = (h||4)::uuid;
perform pg_temp.cancel((u||3)::uuid, s);
perform pg_temp.t('4''s character is inactive: nobody is seated', who, '2:waitlist 4:waitlist');
perform pg_temp.t('2 is told the seat is open', told, '2:waitlist_open_seat');
update public.characters set active = true where id = (h||4)::uuid;
perform private.advance_waitlist(s);
perform pg_temp.t('active again: 4 is seated', who, '2:waitlist 4:confirmed');
perform pg_temp.t('2''s unsent message is dropped', told, '4:waitlist_seated');
perform pg_temp.cancel((u||4)::uuid, s);
perform pg_temp.t('only 2 waits, setting off: no seat', who, '2:waitlist');
perform pg_temp.t('...and no offer', format('select count(*)::text from public.waitlist_offers where session_id = %L and outcome = ''open''', s), '0');

-- ---- past the cutoff
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values (s, (u||5)::uuid, (h||5)::uuid, 'waitlist', 9);
update public.sessions set starts_at = now() + interval '60 minutes' where id = s;
perform private.advance_waitlist(s);
perform pg_temp.t('at the cutoff: 5 isn''t seated', who, '2:waitlist 5:waitlist');

-- ---- a seat already opened to anyone, and an offer still open
insert into private.waitlist_released(session_id, seats) values (s, 1) on conflict (session_id) do update set seats = 1;
update public.sessions set starts_at = now() + interval '63 minutes' where id = s;
perform private.advance_waitlist(s);
perform pg_temp.t('a seat opened to anyone stays open', who, '2:waitlist 5:waitlist');
delete from private.waitlist_released where session_id = s;
insert into public.waitlist_offers(signup_id, session_id, expires_at)
  select id, s, now() + interval '3 minutes' from public.signups where session_id = s and player_id = (u||2)::uuid;
perform private.advance_waitlist(s);
perform pg_temp.t('2 holds an offer: 5 doesn''t get that seat', who, '2:waitlist 5:waitlist');
update public.profiles set waitlist_auto_seat = true where id = (u||2)::uuid;
perform private.advance_waitlist(s);
perform pg_temp.t('2 turns the setting on while holding it: seated', who, '2:confirmed 5:waitlist');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

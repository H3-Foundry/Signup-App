-- DMs who leave a campaign or lose the role: test for a hosted Supabase
-- project (dev only). Same shape as hand_over_test.sql: everything rolls back,
-- and the "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations 20261230000000_leaving_campaign_dms and
-- 20261230010000_sessions_need_a_dm.
-- Cast: 1 and 2 run A; 3 a fill-in; 4 a player; 5 the only DM of B; 9 an admin.
-- Sessions of A: a1 (published), a2 (draft), a3 (cancelled) by 2, upcoming; a4 by 2,
-- in progress; a5 by 2, past; a6 with no DM; a7 by 3, upcoming; a8 by 3, past.
-- B: b1 with no DM, b2 (draft) by 5, b3 (draft) with no DM.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000c9';   -- + 1..9: accounts
  k text := 'c2000000-0000-4000-8000-0000000000c';   -- + a, b: campaigns
  s text := 'c4000000-0000-4000-8000-0000000000';    -- + a1..: sessions
  ve uuid := 'c0000000-0000-4000-8000-0000000000c1';
  runs text; man text; edit text; rem text; role text; block text; pub text; note text;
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
  select (u||g)::uuid, 'zz-ld'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_ld_'||g,'provider_id','977'||g,'custom_claims',jsonb_build_object('global_name','ZZ Ld '||g)), '{"provider":"discord"}'::jsonb
  from unnest(array[1,2,3,4,5,9]) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid, (u||5)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Ld Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select ('c1000000-0000-4000-8000-0000000000'||lpad(g::text,2,'0'))::uuid, ve, 'ZZ T'||g from generate_series(1,11) g;
insert into public.campaigns(id, name, type_id)
  select (k||x)::uuid, 'ZZ Ld '||upper(x), (select id from public.campaign_types where key = 'ongoing') from unnest(array['a','b']) x;
insert into public.campaign_staff(campaign_id, profile_id)
  values ((k||'a')::uuid, (u||1)::uuid), ((k||'a')::uuid, (u||2)::uuid), ((k||'b')::uuid, (u||5)::uuid);
insert into public.sessions(id, campaign_id, dm_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.id)::uuid, (k||left(x.id,1))::uuid, (u||x.dm)::uuid, 'ZZ '||x.id, ve, ('c1000000-0000-4000-8000-0000000000'||lpad(x.tb::text,2,'0'))::uuid,
         now() + x.h * interval '1 hour', now() + (x.h + 3) * interval '1 hour', 4, x.st::public.session_status,
         now() - interval '9 days', now() - interval '9 days'
  from (values ('a1',1,24,'2','published'), ('a2',2,48,'2','draft'), ('a3',3,72,'2','cancelled'),
               ('a4',4,-1,'2','published'), ('a5',5,-72,'2','published'), ('a6',6,96,null,'published'),
               ('a7',7,24,'3','published'), ('a8',8,-72,'3','published'),
               ('b1',9,24,null,'published'), ('b2',10,48,'5','draft'), ('b3',11,72,null,'draft')) x(id,tb,h,dm,st);
insert into public.characters(id, owner_id, name, campaign_id) values ('c3000000-0000-4000-8000-0000000000c4', (u||4)::uuid, 'ZZ Ch4', (k||'a')::uuid);
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, note_to_dm)
  values ((s||'a5')::uuid, (u||4)::uuid, 'c3000000-0000-4000-8000-0000000000c4', 'confirmed', now(), 'ZZ private');

runs  := 'select string_agg(right(id::text,2)||''=''||coalesce(right(dm_id::text,1),''-''), '' '' order by id) from public.sessions where campaign_id in ('''||k||'a'','''||k||'b'')';
man   := 'select public.session_access('''||s||'%s'')';
edit  := 'update public.sessions set description = ''x'' where id = '''||s||'%s'' returning 1';
rem   := 'select public.remove_campaign_dm('''||k||'%s'', '''||u||'%s'')::text';
role  := 'select public.set_role('''||u||'%s'', ''%s'')::text';
block := 'select string_agg(right(session_id::text,2)||'' ''||named, '', '') from public.role_blockers('''||u||'%s'')';
pub   := 'update public.sessions set status = ''%s'' where id = '''||s||'%s'' returning status::text';
note  := 'select count(*)::text from public.list_signup_notes(false) where body = ''ZZ private''';

-- ---- before
perform pg_temp.t('2 manages a past session', u||2, format(man, 'a5'), 'edit');
perform pg_temp.t('2 reads its note', u||2, note, '1');
perform pg_temp.t('a fill-in manages theirs', u||3, format(man, 'a8'), 'edit');
perform pg_temp.t('...and no other', u||3, format(man, 'a5'), '<null>');
perform pg_temp.t('a player manages nothing', u||4, format(man, 'a5'), '<null>');
perform pg_temp.t('anon can''t ask', 'anon', format(man, 'a5'), 'ERR: permission denied%');

-- ---- removing a co-DM
perform pg_temp.t('a fill-in can''t remove', u||3, format(rem, 'a', 2), 'ERR: NOT_ALLOWED');
perform pg_temp.t('removing a fill-in changes nothing', u||1, format(rem, 'a', 3), '');
perform pg_temp.t('...still named', 'postgres', runs, 'a1=2 a2=2 a3=2 a4=2 a5=2 a6=- a7=3 a8=3 b1=- b2=5 b3=-');
perform pg_temp.t('...and in charge', u||3, format(man, 'a8'), 'edit');
perform pg_temp.t('1 removes 2', u||1, format(rem, 'a', 2), '');
perform pg_temp.t('off the upcoming ones only', 'postgres', runs, 'a1=- a2=- a3=- a4=2 a5=2 a6=- a7=3 a8=3 b1=- b2=5 b3=-');
perform pg_temp.t('nothing else changed', 'postgres', 'select status::text from public.sessions where id = '''||s||'a1''', 'published');
perform pg_temp.t('no access: upcoming', u||2, format(man, 'a1'), '<null>');
perform pg_temp.t('only reading: in progress', u||2, format(man, 'a4'), 'read');
perform pg_temp.t('only reading: past', u||2, format(man, 'a5'), 'read');
perform pg_temp.t('can''t edit a past one', u||2, format(edit, 'a5'), '<null>');
perform pg_temp.t('reads its signups', u||2, 'select count(*)::text from public.signups where session_id = '''||s||'a5''', '1');
perform pg_temp.t('reads its note', u||2, note, '1');
perform pg_temp.t('1 still can', u||1, note, '1');
perform pg_temp.t('2 can archive it for themselves', u||2, 'select public.archive_signup_note((select id from public.list_signup_notes(false) where body = ''ZZ private''), true)::text', '');
perform pg_temp.t('...not for 1', u||1, note, '1');
perform pg_temp.t('2 can''t enter attendance', u||2, 'select public.save_attendance('''||s||'a5'', array['''||u||'4'']::uuid[], array[]::uuid[])::text', 'ERR: NOT_ALLOWED');
perform pg_temp.t('2 can''t write a recap', u||2, 'update public.sessions set recap = ''x'' where id = '''||s||'a5'' returning 1', '<null>');
perform pg_temp.t('can''t see a draft', u||2, 'select count(*)::text from public.sessions where id = '''||s||'a2''', '0');

-- ---- coming back
perform pg_temp.t('2 fills in on a1', u||1, 'update public.sessions set dm_id = '''||u||'2'' where id = '''||s||'a1'' returning 1', '1');
perform pg_temp.t('access to a1', u||2, format(edit, 'a1'), '1');
perform pg_temp.t('a5 is still only reading', u||2, format(man, 'a5'), 'read');
update public.sessions set dm_id = null where id = (s||'a5')::uuid;
update public.sessions set dm_id = (u||2)::uuid where id = (s||'a5')::uuid;
perform pg_temp.t('named on a5 again: access', u||2, format(man, 'a5'), 'edit');
perform pg_temp.t('2 rejoins A', u||1, 'select public.add_campaign_dm('''||k||'a'', '''||u||'2'')::text', '');
perform pg_temp.t('access to all', u||2, format(man, 'a4'), 'edit');
perform pg_temp.t('and is removed again', u||1, format(rem, 'a', 2), '');
perform pg_temp.t('only reading again', u||2, format(man, 'a5'), 'read');

-- ---- the last DM
perform pg_temp.t('1 can''t leave A alone', u||1, format(rem, 'a', 1), 'ERR: LAST_DM');
perform pg_temp.t('nor can an admin take the last one', u||9, format(rem, 'b', 5), 'ERR: LAST_DM_SESSIONS');
perform pg_temp.t('5 is still there', u||5, format(man, 'b1'), 'edit');

-- ---- back to player
perform pg_temp.t('only admins see blockers', u||1, format(block, 5), 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon can''t ask that', 'anon', format(block, 5), 'ERR: permission denied%');
perform pg_temp.t('5: b1 names nobody', u||9, format(block, 5), 'b1 false');
perform pg_temp.t('5 stays a DM', u||9, format(role, 5, 'player'), 'ERR: ROLE_HAS_SESSIONS');
perform pg_temp.t('...with b2', 'postgres', runs, '%b2=5%');
perform pg_temp.t('3: named on a7', u||9, format(block, 3), 'a7 true');
perform pg_temp.t('3 stays a DM', u||9, format(role, 3, 'player'), 'ERR: ROLE_HAS_SESSIONS');
perform pg_temp.t('1: a1 and a6 have only them', u||9, format(block, 1), 'a1 false, a6 false');
perform pg_temp.t('to admin is fine', u||9, format(role, 5, 'admin'), 'admin');
perform pg_temp.t('admin to player isn''t', u||9, format(role, 5, 'player'), 'ERR: ROLE_HAS_SESSIONS');
perform pg_temp.t('name 3 on b1', u||9, 'update public.sessions set dm_id = '''||u||'3'' where id = '''||s||'b1'' returning 1', '1');
perform pg_temp.t('5 becomes a player', u||9, format(role, 5, 'player'), 'player');
perform pg_temp.t('off the draft, which stays', 'postgres', runs, '%b1=3 b2=- b3=-');
perform pg_temp.t('player to player', u||9, format(role, 4, 'player'), 'player');

-- ---- publishing
perform pg_temp.t('no DM left in B', u||9, format(pub, 'published', 'b2'), 'ERR: NO_VALID_DM');
perform pg_temp.t('...still a draft', 'postgres', 'select status::text from public.sessions where id = '''||s||'b2''', 'draft');
perform pg_temp.t('3''s name can''t come off b1', u||9, 'update public.sessions set dm_id = null where id = '''||s||'b1'' returning 1', 'ERR: NO_VALID_DM');
perform pg_temp.t('b1 can be edited', u||9, format(edit, 'b1'), '1');
perform pg_temp.t('b1 can be cancelled', u||9, format(pub, 'cancelled', 'b1'), 'cancelled');
perform pg_temp.t('b2 with a DM named', u||9, 'update public.sessions set dm_id = '''||u||'3'', status = ''published'' where id = '''||s||'b2'' returning status::text', 'published');
perform pg_temp.t('B gets a DM', u||9, 'select public.add_campaign_dm('''||k||'b'', '''||u||'1'')::text', '');
perform pg_temp.t('b3 names nobody, but can be published now', u||1, format(pub, 'published', 'b3'), 'published');
update public.sessions set status = 'cancelled' where id in ((s||'a7')::uuid, (s||'a8')::uuid);
update public.profiles set role = 'player' where id = (u||3)::uuid;
perform pg_temp.t('a past session can be restored, though its DM is a player now', u||1, format(pub, 'published', 'a8'), 'published');
perform pg_temp.t('an upcoming one can''t', u||1, format(pub, 'published', 'a7'), 'ERR: NO_VALID_DM');

-- ---- handing over
perform pg_temp.t('9 hands A from 1 to 5', u||9, 'update public.sessions set dm_id = '''||u||'1'' where id = '''||s||'a5'' returning 1', '1');
update public.profiles set role = 'dm' where id = (u||5)::uuid;
perform pg_temp.t('...done', u||9, 'select (public.hand_over_campaign('''||k||'a'', '''||u||'1'', '''||u||'5'') >= 0)::text', 'true');
perform pg_temp.t('1 can read what they ran', u||1, format(man, 'a5'), 'read');
perform pg_temp.t('...with its note', u||1, note, '1');
perform pg_temp.t('...but not edit it', u||1, format(edit, 'a5'), '<null>');
perform pg_temp.t('...nor open one they didn''t run', u||1, format(man, 'a4'), '<null>');
perform pg_temp.t('5 can edit it', u||5, format(man, 'a5'), 'edit');
update public.profiles set role = 'player' where id = (u||1)::uuid;
perform pg_temp.t('a player reads nothing', u||1, format(man, 'a5'), '<null>');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

-- Handing over a campaign: test for a hosted Supabase project (dev only).
-- Same shape as bans_test.sql: everything rolls back, and the "error" starts
-- with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migration 20261229041500_hand_over_campaign.
-- Cast: 1 runs A and B; 2 A's co-DM; 3 a DM elsewhere; 4 a player; 5 staff of A
-- set back to player; 9 an admin.
-- Sessions of A: a1, a2 (draft), a4 (cancelled) by 1; a3 by 2; a5 with no DM;
-- a6 by 1, in progress; a7 by 1, past; a8 by 5. b1 in B by 1.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009f';   -- + 1..9: accounts
  k text := 'b2000000-0000-4000-8000-0000000000e';   -- + a, b: campaigns
  s text := 'b4000000-0000-4000-8000-0000000000';    -- + a1..a8, b1: sessions
  ve uuid := 'b0000000-0000-4000-8000-0000000000e1';
  hand text; prev text; dms text; runs text;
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
  select (u||g)::uuid, 'zz-ho'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_ho_'||g,'provider_id','973'||g,'custom_claims',jsonb_build_object('global_name','ZZ Ho '||g)), '{"provider":"discord"}'::jsonb
  from unnest(array[1,2,3,4,5,9]) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid, (u||5)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Ho Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select ('b1000000-0000-4000-8000-0000000000e'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,9) g;
insert into public.campaigns(id, name, type_id)
  select (k||x)::uuid, 'ZZ Ho '||upper(x), (select id from public.campaign_types where key = 'ongoing') from unnest(array['a','b']) x;
insert into public.campaign_staff(campaign_id, profile_id)
  values ((k||'a')::uuid, (u||1)::uuid), ((k||'b')::uuid, (u||1)::uuid), ((k||'a')::uuid, (u||2)::uuid), ((k||'a')::uuid, (u||5)::uuid);
insert into public.sessions(id, campaign_id, dm_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.id)::uuid, (k||left(x.id,1))::uuid, (u||x.dm)::uuid, 'ZZ '||x.id, ve, ('b1000000-0000-4000-8000-0000000000e'||x.tb)::uuid,
         now() + x.h * interval '1 hour', now() + (x.h + 3) * interval '1 hour', 4, x.st::public.session_status,
         now() - interval '9 days', now() - interval '9 days'
  from (values ('a1',1,24,'1','published'), ('a2',2,48,'1','draft'), ('a3',3,72,'2','published'), ('a4',4,96,'1','cancelled'),
               ('a5',5,120,null,'published'), ('a6',6,-1,'1','published'), ('a7',7,-72,'1','published'), ('a8',8,144,'5','published'),
               ('b1',9,24,'1','published')) x(id,tb,h,dm,st);
update public.profiles set role = 'player' where id = (u||5)::uuid;
insert into public.characters(id, owner_id, name, campaign_id) values ('b3000000-0000-4000-8000-0000000000e3', (u||3)::uuid, 'ZZ Ch3', (k||'a')::uuid);
insert into public.signups(session_id, player_id, character_id, status, confirmed_at)
  values ((s||'a1')::uuid, (u||3)::uuid, 'b3000000-0000-4000-8000-0000000000e3', 'confirmed', now());

hand := 'select public.hand_over_campaign('''||k||'%s'', '''||u||'%s'', '''||u||'%s'')::text';
prev := 'select string_agg(right(title,2)||'' ''||session_status||coalesce(''/''||new_dm_place, ''''), '', '') from public.preview_hand_over('''||k||'%s'', '''||u||'%s'', '''||u||'%s'')';
dms  := 'select coalesce(string_agg(right(display_name,1)||'' ''||role, '', ''), ''none'') from public.list_campaign_dms('''||k||'a'')';
runs := 'select string_agg(right(id::text,2)||''=''||coalesce(right(dm_id::text,1),''-''), '' '' order by id) from public.sessions where campaign_id in ('''||k||'a'','''||k||'b'')';

-- ---- names
perform pg_temp.t('admin sees names, former DM last', u||9, dms, '1 dm, 2 dm, 5 player');
perform pg_temp.t('so does the campaign''s DM', u||1, dms, '1 dm, 2 dm, 5 player');
perform pg_temp.t('another DM: nothing', u||3, dms, 'none');
perform pg_temp.t('former DM: nothing', u||5, dms, 'none');
perform pg_temp.t('anon', 'anon', dms, 'ERR: permission denied%');

-- ---- who may, and refusals
perform pg_temp.t('the DM can''t hand over', u||1, format(hand, 'a', 1, 3), 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or preview', u||1, format(prev, 'a', 1, 3), 'ERR: NOT_ALLOWED');
perform pg_temp.t('player', u||4, format(hand, 'a', 1, 3), 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon hand over', 'anon', format(hand, 'a', 1, 3), 'ERR: permission denied%');
perform pg_temp.t('to a player', u||9, format(hand, 'a', 1, 4), 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('to the same DM', u||9, format(hand, 'a', 1, 1), 'ERR: SAME_DM');
perform pg_temp.t('from someone who isn''t its DM', u||9, format(hand, 'a', 3, 2), 'ERR: NOT_A_CAMPAIGN_DM');
perform pg_temp.t('unknown campaign', u||9, format(hand, 'f', 1, 3), 'ERR: CAMPAIGN_NOT_FOUND');
perform pg_temp.t('unknown new DM', u||9, format(hand, 'a', 1, 8), 'ERR: DM_NOT_ELIGIBLE');
perform pg_temp.t('nothing changed so far', 'postgres', runs, 'a1=1 a2=1 a3=2 a4=1 a5=- a6=1 a7=1 a8=5 b1=1');

-- ---- 1 hands A to 3
perform pg_temp.t('preview: not started, 1''s own, and 3''s seat', u||9, format(prev, 'a', 1, 3), 'a1 published/confirmed, a2 draft, a4 cancelled');
perform pg_temp.t('hand over', u||9, format(hand, 'a', 1, 3), '3');
perform pg_temp.t('only those sessions moved', 'postgres', runs, 'a1=3 a2=3 a3=2 a4=3 a5=- a6=1 a7=1 a8=5 b1=1');
perform pg_temp.t('DMs swapped, co-DM stays', u||9, dms, '2 dm, 3 dm, 5 player');
perform pg_temp.t('1 can''t edit A any more', u||1, 'update public.campaigns set description = ''x'' where id = '''||k||'a'' returning 1', '<null>');
perform pg_temp.t('3 can', u||3, 'update public.campaigns set description = ''x'' where id = '''||k||'a'' returning 1', '1');
perform pg_temp.t('1 still runs B', u||1, 'update public.campaigns set description = ''x'' where id = '''||k||'b'' returning 1', '1');
perform pg_temp.t('3 keeps the seat', 'postgres', 'select status::text from public.signups where player_id = '''||u||'3''', 'confirmed');
perform pg_temp.t('1 keeps the DM role', 'postgres', 'select role::text from public.profiles where id = '''||u||'1''', 'dm');
perform pg_temp.t('a second time', u||9, format(hand, 'a', 1, 3), 'ERR: NOT_A_CAMPAIGN_DM');

-- ---- a former DM hands over to a co-DM
perform pg_temp.t('from a former DM to the co-DM', u||9, format(hand, 'a', 5, 2), '1');
perform pg_temp.t('co-DM isn''t listed twice', u||9, dms, '2 dm, 3 dm');
perform pg_temp.t('a8 moved', 'postgres', 'select right(dm_id::text,1) from public.sessions where id = '''||s||'a8''', '2');

-- ---- the last DM, nothing scheduled
delete from public.sessions where id = (s||'b1')::uuid;
perform pg_temp.t('preview: no sessions', u||9, format(prev, 'b', 1, 2), '<null>');
perform pg_temp.t('hand over B', u||9, format(hand, 'b', 1, 2), '0');
perform pg_temp.t('2 runs B', u||2, 'update public.campaigns set description = ''y'' where id = '''||k||'b'' returning 1', '1');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

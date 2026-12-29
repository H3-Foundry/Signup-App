-- Profile page test for a hosted Supabase project (dev only, never prod).
-- Same shape as smoke_test.sql: one DO block that creates fake users and data,
-- runs the queries the profile page makes (src/app/profile/actions.ts and
-- src/lib/profile/data.ts) as each kind of user, then RAISES on purpose so the
-- whole block rolls back. Nothing is left behind.
-- The "error" you get back starts with TEST_RESULTS and holds a JSON array:
-- every entry should have "ok": true.
do $do$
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

-- fixtures (as postgres): p1, p2 (players), dm (runs ZZ Profile Camp)
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000000d1','zz-pdm@example.invalid','{"full_name":"zz_prof_dm","provider_id":"9101"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000000a1','zz-pp1@example.invalid','{"full_name":"zz_prof_p1","provider_id":"9102"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000000a2','zz-pp2@example.invalid','{"full_name":"zz_prof_p2","provider_id":"9103"}','{"provider":"discord"}');
update public.profiles set role='dm' where id='00000000-0000-4000-8000-0000000000d1';
insert into public.campaigns(id, name, type_id, created_by)
  select '50000000-0000-4000-8000-000000000001', 'ZZ Profile Camp', id, '00000000-0000-4000-8000-0000000000d1'
  from public.campaign_types where key='ongoing';
insert into public.campaign_staff(campaign_id, profile_id)
  values ('50000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000000d1')
  on conflict do nothing;
-- A second campaign with no staff, for characters outside the DM's campaign.
insert into public.campaigns(id, name, type_id)
  select '50000000-0000-4000-8000-000000000002', 'ZZ Other Camp', id
  from public.campaign_types where key='one_shot';
-- A character of p1's with a known id, so other users can target it by id
-- (they can't look it up themselves: RLS hides it from them).
insert into public.characters(id, owner_id, name)
  values ('40000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000a1', 'Fixture');

-- display name
perform pg_temp.t('p1 renames self', '00000000-0000-4000-8000-0000000000a1', $$update public.profiles set display_name='Renamed One' where id='00000000-0000-4000-8000-0000000000a1' returning display_name$$, 'Renamed One');
perform pg_temp.t('p1 cannot rename p2 (0 rows)', '00000000-0000-4000-8000-0000000000a1', $$with u as (update public.profiles set display_name='Hacked' where id='00000000-0000-4000-8000-0000000000a2' returning 1) select count(*)::text from u$$, '0');
perform pg_temp.t('blank display name refused', '00000000-0000-4000-8000-0000000000a1', $$update public.profiles set display_name='   ' where id=auth.uid() returning 1$$, 'ERR: new row for relation%violates check constraint%');
perform pg_temp.t('65-char display name refused', '00000000-0000-4000-8000-0000000000a1', $$update public.profiles set display_name=repeat('x',65) where id=auth.uid() returning 1$$, 'ERR: new row for relation%violates check constraint%');

-- time format (12h/24h display setting)
perform pg_temp.t('time_format defaults to 12h', '00000000-0000-4000-8000-0000000000a1', $$select time_format from public.profiles where id=auth.uid()$$, '12h');
perform pg_temp.t('p1 sets own time_format to 24h', '00000000-0000-4000-8000-0000000000a1', $$update public.profiles set time_format='24h' where id=auth.uid() returning time_format$$, '24h');
perform pg_temp.t('other time_format values refused', '00000000-0000-4000-8000-0000000000a1', $$update public.profiles set time_format='am/pm' where id=auth.uid() returning 1$$, 'ERR: new row for relation%violates check constraint%');
perform pg_temp.t('p1 cannot set p2''s time_format (0 rows)', '00000000-0000-4000-8000-0000000000a1', $$with u as (update public.profiles set time_format='24h' where id='00000000-0000-4000-8000-0000000000a2' returning 1) select count(*)::text from u$$, '0');
perform pg_temp.t('anon cannot set time_format', 'anon', $$update public.profiles set time_format='24h' returning 1$$, 'ERR: permission denied%');

-- add character
perform pg_temp.t('p1 adds character, owner defaults to p1', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name, species, campaign_id) values ('Brin', 'Dwarf', '50000000-0000-4000-8000-000000000002') returning owner_id::text$$, '00000000-0000-4000-8000-0000000000a1');
perform pg_temp.t('same name, same campaign, other case -> duplicate', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name, campaign_id) values ('brin', '50000000-0000-4000-8000-000000000002') returning 1$$, 'ERR: duplicate key value%');
perform pg_temp.t('same name in a campaign is allowed', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name, campaign_id) values ('Brin', '50000000-0000-4000-8000-000000000001') returning name$$, 'Brin');
perform pg_temp.t('p1 cannot add a character for p2', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(owner_id, name) values ('00000000-0000-4000-8000-0000000000a2', 'Sneaky') returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('p2 can reuse the name Brin', '00000000-0000-4000-8000-0000000000a2', $$insert into public.characters(name, campaign_id) values ('Brin', '50000000-0000-4000-8000-000000000002') returning name$$, 'Brin');
perform pg_temp.t('p1 adds a second character in Other Camp', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name, campaign_id) values ('Cora', '50000000-0000-4000-8000-000000000002') returning name$$, 'Cora');
perform pg_temp.t('character with no campaign', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name) values ('Nomad') returning name$$, 'Nomad');
perform pg_temp.t('blank character name refused', '00000000-0000-4000-8000-0000000000a1', $$insert into public.characters(name, campaign_id) values ('  ', '50000000-0000-4000-8000-000000000002') returning 1$$, 'ERR: new row for relation%violates check constraint%');

-- list (character_summary, filtered by owner as the page does)
perform pg_temp.t('p1 lists own characters', '00000000-0000-4000-8000-0000000000a1', $$select count(*)::text from public.character_summary where owner_id=auth.uid()$$, '5');
perform pg_temp.t('p2 sees only own character', '00000000-0000-4000-8000-0000000000a2', $$select count(*)::text from public.character_summary$$, '1');
perform pg_temp.t('DM sees p1''s campaign character (why the page filters by owner)', '00000000-0000-4000-8000-0000000000d1', $$select count(*)::text from public.character_summary where owner_id='00000000-0000-4000-8000-0000000000a1'$$, '1');
perform pg_temp.t('anon cannot read characters', 'anon', $$select count(*)::text from public.character_summary$$, 'ERR: permission denied%');
perform pg_temp.t('campaign list with signup-open status', '00000000-0000-4000-8000-0000000000a1', $$select count(*)::text from public.campaigns c join public.campaign_statuses cs on cs.id = c.status_id where c.name like 'ZZ %' and cs.allows_signups$$, '2');

-- rename character
perform pg_temp.t('p1 renames own character', '00000000-0000-4000-8000-0000000000a1', $$with u as (update public.characters set name='Brin Stonefoot' where owner_id=auth.uid() and campaign_id='50000000-0000-4000-8000-000000000002' and name='Brin' returning 1) select count(*)::text from u$$, '1');
perform pg_temp.t('rename into an existing name -> duplicate', '00000000-0000-4000-8000-0000000000a1', $$update public.characters set name='brin stonefoot' where owner_id=auth.uid() and name='Cora' returning 1$$, 'ERR: duplicate key value%');
perform pg_temp.t('p2 cannot rename p1''s character (0 rows)', '00000000-0000-4000-8000-0000000000a2', $$with u as (update public.characters set name='Mine now' where owner_id='00000000-0000-4000-8000-0000000000a1' returning 1) select count(*)::text from u$$, '0');
perform pg_temp.t('DM cannot rename p1''s character (0 rows)', '00000000-0000-4000-8000-0000000000d1', $$with u as (update public.characters set name='DM edit' where owner_id='00000000-0000-4000-8000-0000000000a1' returning 1) select count(*)::text from u$$, '0');
perform pg_temp.t('p1 cannot move a character to another campaign', '00000000-0000-4000-8000-0000000000a1', $$update public.characters set campaign_id='50000000-0000-4000-8000-000000000001' where owner_id=auth.uid() and name='Cora' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('p1 cannot change active by plain UPDATE', '00000000-0000-4000-8000-0000000000a1', $$update public.characters set active=false where owner_id=auth.uid() and name='Cora' returning 1$$, 'ERR: permission denied%');
perform pg_temp.t('p1 cannot delete a character', '00000000-0000-4000-8000-0000000000a1', $$delete from public.characters where owner_id=auth.uid() returning 1$$, 'ERR: permission denied%');

-- activate / deactivate
perform pg_temp.t('p1 deactivates own', '00000000-0000-4000-8000-0000000000a1', $$select active::text from public.set_character_active((select id from public.characters where owner_id=auth.uid() and name='Brin Stonefoot'), false)$$, 'false');
perform pg_temp.t('change is stamped with p1', '00000000-0000-4000-8000-0000000000a1', $$select active_changed_by::text from public.characters where owner_id=auth.uid() and name='Brin Stonefoot'$$, '00000000-0000-4000-8000-0000000000a1');
perform pg_temp.t('p1 reactivates own', '00000000-0000-4000-8000-0000000000a1', $$select active::text from public.set_character_active((select id from public.characters where owner_id=auth.uid() and name='Brin Stonefoot'), true)$$, 'true');
perform pg_temp.t('p2 cannot toggle p1''s character', '00000000-0000-4000-8000-0000000000a2', $$select active::text from public.set_character_active('40000000-0000-4000-8000-0000000000a1', false)$$, 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon cannot toggle', 'anon', $$select active::text from public.set_character_active(gen_random_uuid(), false)$$, 'ERR: permission denied%');

-- DM block: the player can deactivate, but not reactivate or lift the block
perform pg_temp.t('DM blocks p1''s campaign character', '00000000-0000-4000-8000-0000000000d1', $$select dm_blocked::text from public.set_character_dm_block((select id from public.characters where campaign_id='50000000-0000-4000-8000-000000000001'), true)$$, 'true');
perform pg_temp.t('p1 sees the block', '00000000-0000-4000-8000-0000000000a1', $$select dm_blocked::text from public.character_summary where campaign_id='50000000-0000-4000-8000-000000000001'$$, 'true');
perform pg_temp.t('p1 deactivates a blocked character', '00000000-0000-4000-8000-0000000000a1', $$select active::text from public.set_character_active((select id from public.characters where campaign_id='50000000-0000-4000-8000-000000000001'), false)$$, 'false');
perform pg_temp.t('p1 cannot reactivate a blocked character', '00000000-0000-4000-8000-0000000000a1', $$select active::text from public.set_character_active((select id from public.characters where campaign_id='50000000-0000-4000-8000-000000000001'), true)$$, 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('DM can reactivate it (block stays)', '00000000-0000-4000-8000-0000000000d1', $$select active::text || '|' || dm_blocked::text from public.set_character_active((select id from public.characters where campaign_id='50000000-0000-4000-8000-000000000001'), true)$$, 'true|true');
perform pg_temp.t('p1 cannot lift the block', '00000000-0000-4000-8000-0000000000a1', $$select dm_blocked::text from public.set_character_dm_block((select id from public.characters where campaign_id='50000000-0000-4000-8000-000000000001'), false)$$, 'ERR: NOT_ALLOWED');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

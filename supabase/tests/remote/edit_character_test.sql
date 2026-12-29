-- Editing a character: test for a hosted Supabase project (dev only).
-- Same shape as archive_test.sql: everything rolls back, and the "error" starts
-- with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migration 20261229190000_edit_character.
-- Cast: 1 the campaign's DM; 9 an admin; 4 and 5 players.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009f';   -- + 1..9: accounts
  h text := 'f3000000-0000-4000-8000-00000000000';   -- + 1..4: characters
  ca uuid := 'f2000000-0000-4000-8000-0000000000ea';
  sv text; st text;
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
  select (u||g)::uuid, 'zz-ed'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_ed_'||g,'provider_id','976'||g,'custom_claims',jsonb_build_object('global_name','ZZ Ed '||g)), '{"provider":"discord"}'::jsonb
  from unnest(array[1,4,5,9]) g;
update public.profiles set role = 'dm' where id = (u||1)::uuid;
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.campaigns(id, name, type_id) values (ca, 'ZZ Ed', (select id from public.campaign_types where key = 'ongoing'));
insert into public.campaign_staff(campaign_id, profile_id) values (ca, (u||1)::uuid);
-- 4's: 1 Mira (Fighter 3, Rogue 2), 2 Brin, 3 blocked and deactivated. 5's: 4.
insert into public.characters(id, owner_id, name, species, campaign_id, active, dm_blocked)
  select (h||x.n)::uuid, (u||x.o)::uuid, x.name, 'Elf', ca, x.n <> 3, x.n = 3
  from (values (1,4,'Mira'), (2,4,'Brin'), (3,4,'Blocked'), (4,5,'Theirs')) x(n,o,name);
insert into public.character_classes(character_id, position, class_name, subclass, class_level)
  values ((h||1)::uuid, 1, 'Fighter', 'Champion', 3), ((h||1)::uuid, 2, 'Rogue', null, 2), ((h||4)::uuid, 1, 'Bard', null, 1);

sv := 'select public.save_character('''||h||'%s'', %L, %L, %L)::text';
st := 'select name||'' / ''||coalesce(species, ''-'')||'' / ''||coalesce(classes_text, ''-'')||'' / ''||total_level from public.character_summary where id = '''||h||'%s''';

-- ---- who may
perform pg_temp.t('anon can''t', 'anon', format(sv, 1, 'X', null, '[]'), 'ERR: permission denied%');
perform pg_temp.t('another player can''t', u||5, format(sv, 1, 'X', null, '[]'), 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('the DM can''t', u||1, format(sv, 1, 'X', null, '[]'), 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('an admin can''t', u||9, format(sv, 1, 'X', null, '[]'), 'ERR: CHARACTER_NOT_FOUND');

-- ---- refusals change nothing
perform pg_temp.t('blank name', u||4, format(sv, 1, '  ', null, '[]'), 'ERR: NAME_LENGTH');
perform pg_temp.t('65 characters', u||4, format(sv, 1, repeat('x', 65), null, '[]'), 'ERR: NAME_LENGTH');
perform pg_temp.t('long species', u||4, format(sv, 1, 'Mira', repeat('x', 65), '[]'), 'ERR: SPECIES_LENGTH');
perform pg_temp.t('name taken', u||4, format(sv, 1, 'BRIN', null, '[]'), 'ERR: NAME_TAKEN');
perform pg_temp.t('no list', u||4, format(sv, 1, 'Mira', null, null), 'ERR: CLASS_INVALID');
perform pg_temp.t('not a list', u||4, format(sv, 1, 'Mira', null, '{}'), 'ERR: CLASS_INVALID');
perform pg_temp.t('a class without a name', u||4, format(sv, 1, 'Mira', null, '[{"class_name":" ","class_level":1}]'), 'ERR: CLASS_INVALID');
perform pg_temp.t('without a level', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard"}]'), 'ERR: CLASS_INVALID');
perform pg_temp.t('level 0', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard","class_level":0}]'), 'ERR: CLASS_INVALID');
perform pg_temp.t('level 21', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard","class_level":21}]'), 'ERR: CLASS_INVALID');
perform pg_temp.t('level 2.5', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard","class_level":2.5}]'), 'ERR: CLASS_INVALID');
perform pg_temp.t('long class name', u||4, format(sv, 1, 'Mira', null, jsonb_build_array(jsonb_build_object('class_name', repeat('x', 41), 'class_level', 1))), 'ERR: CLASS_INVALID');
perform pg_temp.t('long subclass', u||4, format(sv, 1, 'Mira', null, jsonb_build_array(jsonb_build_object('class_name', 'Bard', 'class_level', 1, 'subclass', repeat('x', 61)))), 'ERR: CLASS_INVALID');
perform pg_temp.t('the same class twice', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard","class_level":1},{"class_name":"bard ","class_level":2}]'), 'ERR: CLASS_TWICE');
perform pg_temp.t('total 21', u||4, format(sv, 1, 'Mira', null, '[{"class_name":"Bard","class_level":20},{"class_name":"Monk","class_level":1}]'), 'ERR: TOTAL_LEVEL_OVER_20');
perform pg_temp.t('nothing changed', 'postgres', format(st, 1), 'Mira / Elf / Fighter 3 (Champion) / Rogue 2 / 5');

-- ---- saving
perform pg_temp.t('all at once', u||4, format(sv, 1, ' Mirra ', ' Half-Elf ', '[{"class_name":"Rogue","class_level":"3","subclass":" Thief "},{"class_name":"Fighter","class_level":4,"subclass":""},{"class_name":"Gunslinger","class_level":13}]'), '');
perform pg_temp.t('...is saved, in the new order', 'postgres', format(st, 1), 'Mirra / Half-Elf / Rogue 3 (Thief) / Fighter 4 / Gunslinger 13 / 20');
perform pg_temp.t('no classes, no species', u||4, format(sv, 1, 'Mirra', '', '[]'), '');
perform pg_temp.t('...', 'postgres', format(st, 1), 'Mirra / - / - / 0');
perform pg_temp.t('only the case of the name', u||4, format(sv, 2, 'BRIN', 'Elf', '[]'), '');
perform pg_temp.t('a blocked, deactivated one', u||4, format(sv, 3, 'Blocked2', 'Elf', '[{"class_name":"Monk","class_level":1}]'), '');
perform pg_temp.t('...stays that way', 'postgres', format('select dm_blocked||'' ''||active from public.characters where id = %L', h||3), 'true false');
perform pg_temp.t('others untouched', 'postgres', format(st, 4), 'Theirs / Elf / Bard 1 / 1');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

-- Moving and copying characters: test for a hosted Supabase project (dev only).
-- Same shape as archive_test.sql: everything rolls back, and the "error" starts
-- with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migration 20261229170000_character_moves.
-- Cast: 1 the DM of A; 2 the DM of B; 9 an admin; 4 and 5 players.
-- Campaigns: a and b active, c completed, d paused.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009e';   -- + 1..9: accounts
  h text := 'e3000000-0000-4000-8000-00000000000';   -- + 1..8: characters
  k text := 'e2000000-0000-4000-8000-0000000000e';   -- + a, b, c, d: campaigns
  se uuid := 'e4000000-0000-4000-8000-0000000000a1';
  ve uuid := 'e0000000-0000-4000-8000-0000000000e1';
  ad text; mv text; no text; cp text; at text; mine text; lst text; msg text;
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
  select (u||g)::uuid, 'zz-mv'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_mv_'||g,'provider_id','975'||g,'custom_claims',jsonb_build_object('global_name','ZZ Mv '||g)), '{"provider":"discord"}'::jsonb
  from unnest(array[1,2,4,5,9]) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Mv Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('e1000000-0000-4000-8000-0000000000e1', ve, 'ZZ T1');
insert into public.campaigns(id, name, type_id, status_id)
  select (k||x.id)::uuid, 'ZZ Mv '||upper(x.id), (select id from public.campaign_types where key = 'ongoing'),
         (select id from public.campaign_statuses where key = x.st)
  from (values ('a','active'), ('b','active'), ('c','completed'), ('d','paused')) x(id, st);
insert into public.campaign_staff(campaign_id, profile_id) values ((k||'a')::uuid, (u||1)::uuid), ((k||'b')::uuid, (u||2)::uuid);
-- 4's characters: 1 fresh in A, 2 has a cancelled signup, 3 blocked, 4 the same
-- name as 1 but in B, 5 without a campaign, 6 deactivated in A.
-- 5's characters: 7 without a campaign, 8 in A.
insert into public.characters(id, owner_id, name, species, campaign_id, active, dm_blocked)
  select (h||x.n)::uuid, (u||x.o)::uuid, x.name, 'Elf', (k||x.c)::uuid, x.n <> 6, x.n = 3
  from (values (1,4,'Mira','a'), (2,4,'Played','a'), (3,4,'Blocked','a'), (4,4,'mira','b'),
               (5,4,'Idea',null), (6,4,'Resting','a'), (7,5,'Other idea',null), (8,5,'Theirs','a')) x(n,o,name,c);
insert into public.character_classes(character_id, position, class_name, subclass, class_level)
  values ((h||1)::uuid, 1, 'Fighter', 'Champion', 3), ((h||1)::uuid, 2, 'Rogue', null, 2);
insert into public.sessions(id, campaign_id, dm_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  values (se, (k||'a')::uuid, (u||1)::uuid, 'ZZ s', ve, 'e1000000-0000-4000-8000-0000000000e1',
          now() + interval '5 days', now() + interval '5 days 3 hours', 4, 'published', now() - interval '9 days', now() - interval '9 days');
insert into public.signups(session_id, player_id, character_id, status, cancelled_at)
  values (se, (u||4)::uuid, (h||2)::uuid, 'cancelled', now());

ad   := 'insert into public.characters(name, campaign_id) values (%L, %L) returning ''added''';
mv   := 'select public.move_character('''||h||'%s'', '''||k||'%s'')::text';
no   := 'select public.move_character('''||h||'%s'', null)::text';
cp   := 'select (public.copy_character('''||h||'%s'', %L, %L) is not null)::text';
at   := 'select coalesce((select right(name, 1) from public.campaigns where id = campaign_id), ''none'') from public.characters where id = '''||h||'%s''';
mine := 'select coalesce(string_agg(right(x::text, 1), '''' order by x), ''none'') from public.my_movable_characters() x';
lst  := 'select coalesce(string_agg(name||''/''||player_name, '', ''), ''none'') from public.list_movable_characters(%L)';
msg  := 'select coalesce(string_agg(body, '' | '' order by body), ''none'') from public.discord_messages where kind = ''character_moved'' and profile_id = '''||u||'%s''';

-- ---- adding
perform pg_temp.t('add without a campaign', u||5, format(ad, 'ZZ Wings', null), 'added');
perform pg_temp.t('add to an active one', u||5, format(ad, 'ZZ In A', k||'a'), 'added');
perform pg_temp.t('add to a completed one', u||5, format(ad, 'ZZ In C', k||'c'), 'ERR: new row violates row-level security%');
perform pg_temp.t('add to a paused one', u||5, format(ad, 'ZZ In D', k||'d'), 'ERR: new row violates row-level security%');
perform pg_temp.t('add to one that doesn''t exist', u||5, format(ad, 'ZZ In X', gen_random_uuid()), 'ERR: new row violates row-level security%');
perform pg_temp.t('no direct move', u||4, format('update public.characters set campaign_id = null where id = %L returning 1', h||1), 'ERR: permission denied%');
perform pg_temp.t('without a campaign, no signup', u||4, format('select (public.claim_seat(%L, %L)).status::text', se, h||5), 'ERR: CHARACTER_WRONG_CAMPAIGN');
perform pg_temp.t('a DM doesn''t see characters without a campaign', u||1, 'select count(*)::text from public.characters where campaign_id is null', '0');
perform pg_temp.t('an admin does', u||9, format('select count(*)::text from public.characters where id in (%L, %L)', h||5, h||7), '2');

-- ---- which can move
perform pg_temp.t('own list: not 2 (signup) or 3 (blocked)', u||4, mine, '1456');
perform pg_temp.t('the DM''s list for A', u||1, format(lst, k||'a'), 'Mira/ZZ Mv 4, Resting/ZZ Mv 4, Theirs/ZZ Mv 5, ZZ In A/ZZ Mv 5');
perform pg_temp.t('another DM gets nothing', u||2, format(lst, k||'a'), 'none');
perform pg_temp.t('a player gets nothing', u||4, format(lst, k||'a'), 'none');
perform pg_temp.t('without a campaign: not for a DM', u||1, format(lst, null), 'none');
perform pg_temp.t('...or a player', u||4, format(lst, null), 'none');
perform pg_temp.t('...but for an admin', u||9, 'select count(*)::text from public.list_movable_characters(null) where player_name like ''ZZ Mv %''', '3');
perform pg_temp.t('anon has no list', 'anon', format(lst, k||'a'), 'ERR: permission denied%');

-- ---- refusals
perform pg_temp.t('anon can''t move', 'anon', format(mv, 1, 'b'), 'ERR: permission denied%');
perform pg_temp.t('another player can''t', u||5, format(mv, 1, 'b'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('another campaign''s DM can''t', u||2, format(mv, 1, 'b'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a DM can''t take one without a campaign', u||1, format(mv, 7, 'a'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a DM can''t move one out to none', u||1, format(no, 8), 'ERR: NOT_ALLOWED');
perform pg_temp.t('unknown character', u||4, 'select public.move_character(gen_random_uuid(), null)::text', 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('a cancelled signup counts', u||4, format(mv, 2, 'b'), 'ERR: CHARACTER_HAS_SIGNUPS');
perform pg_temp.t('...for an admin too', u||9, format(mv, 2, 'b'), 'ERR: CHARACTER_HAS_SIGNUPS');
perform pg_temp.t('blocked', u||4, format(mv, 3, 'b'), 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('blocked, by the DM', u||1, format(mv, 3, 'b'), 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('same name there', u||4, format(mv, 1, 'b'), 'ERR: NAME_TAKEN');
perform pg_temp.t('already there', u||4, format(mv, 1, 'a'), 'ERR: SAME_CAMPAIGN');
perform pg_temp.t('to a completed one', u||4, format(mv, 1, 'c'), 'ERR: CAMPAIGN_NOT_OPEN');
perform pg_temp.t('to a paused one', u||9, format(mv, 1, 'd'), 'ERR: CAMPAIGN_NOT_OPEN');
perform pg_temp.t('nothing moved', 'postgres', format(at, 1), 'A');

-- ---- moving
perform pg_temp.t('own: into B', u||4, format(mv, 5, 'b'), '');
perform pg_temp.t('it''s in B', 'postgres', format(at, 5), 'B');
perform pg_temp.t('own: back to none', u||4, format(no, 5), '');
perform pg_temp.t('it has none', 'postgres', format(at, 5), 'none');
perform pg_temp.t('no message about own moves', 'postgres', format(msg, 4), 'none');
perform pg_temp.t('the DM moves 6 to B', u||1, format(mv, 6, 'b'), '');
perform pg_temp.t('6 stays deactivated', 'postgres', format('select active::text from public.characters where id = %L', h||6), 'false');
perform pg_temp.t('4 is told', 'postgres', format(msg, 4), 'Your character **Resting** was moved from ZZ Mv A to ZZ Mv B.');
perform pg_temp.t('A''s DM can''t move it back', u||1, format(mv, 6, 'a'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('an admin gives 7 a campaign', u||9, format(mv, 7, 'a'), '');
perform pg_temp.t('an admin takes 8 out', u||9, format(no, 8), '');
perform pg_temp.t('5 is told both', 'postgres', format(msg, 5), 'Your character **Other idea** was moved to ZZ Mv A. | Your character **Theirs** was moved from ZZ Mv A and has no campaign for now.');
perform pg_temp.t('7 signs up in A', u||5, format('select (public.claim_seat(%L, %L)).status::text', se, h||7), 'confirmed');
perform pg_temp.t('...and can''t move any more', u||5, format(mv, 7, 'b'), 'ERR: CHARACTER_HAS_SIGNUPS');

-- ---- copying
perform pg_temp.t('copy into B', u||4, format(cp, 1, k||'b', ' Copy 1 of Mira '), 'true');
perform pg_temp.t('species, classes, active', 'postgres', format('select species||'', ''||classes_text||'', ''||active from public.character_summary where name = ''Copy 1 of Mira'' and owner_id = %L', u||4), 'Elf, Fighter 3 (Champion) / Rogue 2, true');
perform pg_temp.t('copy without a campaign', u||4, format(cp, 1, null, 'Copy 2 of Mira'), 'true');
perform pg_temp.t('a played one', u||4, format(cp, 2, k||'b', 'Copy 1 of Played'), 'true');
perform pg_temp.t('...the copy can move', u||4, format('select public.move_character((select id from public.characters where name = ''Copy 1 of Played'' and owner_id = auth.uid()), %L)::text', k||'a'), '');
perform pg_temp.t('a deactivated one', u||4, format(cp, 6, null, 'Copy 1 of Resting'), 'true');
perform pg_temp.t('...is active', 'postgres', format('select active::text from public.characters where name = ''Copy 1 of Resting'' and owner_id = %L', u||4), 'true');
perform pg_temp.t('same campaign, same name', u||4, format(cp, 1, k||'a', 'MIRA'), 'ERR: NAME_TAKEN');
perform pg_temp.t('a blocked one', u||4, format(cp, 3, null, 'Copy 1 of Blocked'), 'ERR: CHARACTER_BLOCKED');
perform pg_temp.t('someone else''s', u||5, format(cp, 1, null, 'x'), 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('...by the DM', u||1, format(cp, 1, null, 'x'), 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('...by an admin', u||9, format(cp, 1, null, 'x'), 'ERR: CHARACTER_NOT_FOUND');
perform pg_temp.t('into a completed one', u||4, format(cp, 1, k||'c', 'x'), 'ERR: CAMPAIGN_NOT_OPEN');
perform pg_temp.t('blank name', u||4, format(cp, 1, null, '  '), 'ERR: NAME_LENGTH');
perform pg_temp.t('65 characters', u||4, format(cp, 1, null, repeat('x', 65)), 'ERR: NAME_LENGTH');
perform pg_temp.t('anon can''t copy', 'anon', format(cp, 1, null, 'x'), 'ERR: permission denied%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

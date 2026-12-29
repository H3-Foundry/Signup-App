-- Archiving players: test for a hosted Supabase project (dev only).
-- Same shape as bans_test.sql: everything rolls back, and the "error" starts
-- with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migration 20261229050000_archive_players.
-- Cast: 1 a DM running A; 2 a DM; 9 an admin; 4 to 8 players.
-- Sessions in A: a1 and a2 upcoming, a9 in the past. b1 in B (campaign B is 2's).
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009d';   -- + 1..9: accounts
  h text := 'd3000000-0000-4000-8000-0000000000';    -- + campaign (a, b) + 4..8: characters
  k text := 'd2000000-0000-4000-8000-0000000000e';   -- + a, b: campaigns
  s text := 'd4000000-0000-4000-8000-0000000000';    -- + a1, a2, a9, b1: sessions
  ve uuid := 'd0000000-0000-4000-8000-0000000000e1';
  live text; claim text; arch text; back text; stat text; msgs text; att text; block text; q text;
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
  select (u||g)::uuid, 'zz-ar'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_ar_'||g,'provider_id','974'||g,'custom_claims',jsonb_build_object('global_name','ZZ Ar '||g)), '{"provider":"discord"}'::jsonb
  from unnest(array[1,2,4,5,6,7,8,9]) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Ar Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select ('d1000000-0000-4000-8000-0000000000e'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,4) g;
insert into public.campaigns(id, name, type_id)
  select (k||x)::uuid, 'ZZ Ar '||upper(x), (select id from public.campaign_types where key = 'ongoing') from unnest(array['a','b']) x;
insert into public.campaign_staff(campaign_id, profile_id) values ((k||'a')::uuid, (u||1)::uuid), ((k||'b')::uuid, (u||2)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||x||g)::uuid, (u||g)::uuid, 'ZZ '||upper(x)||g, (k||x)::uuid from unnest(array['a','b']) x, generate_series(4,8) g;
insert into public.sessions(id, campaign_id, dm_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.id)::uuid, (k||left(x.id,1))::uuid, (u||x.dm)::uuid, 'ZZ '||x.id, ve, ('d1000000-0000-4000-8000-0000000000e'||x.tb)::uuid,
         now() + x.d * interval '1 day', now() + x.d * interval '1 day' + interval '3 hours', x.cap, 'published',
         now() - interval '9 days', now() - interval '9 days'
  from (values ('a1',1,5,1,'1'), ('a2',2,6,4,'1'), ('a9',3,-3,4,'1'), ('b1',4,7,4,'2')) x(id,tb,d,cap,dm);
-- a1: 4 has the only seat, 5 waits. 4 also sits in b1, and sat in a9.
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank)
  values ((s||'a1')::uuid, (u||4)::uuid, (h||'a4')::uuid, 'confirmed', now(), null),
         ((s||'a1')::uuid, (u||5)::uuid, (h||'a5')::uuid, 'waitlist', null, 1),
         ((s||'b1')::uuid, (u||4)::uuid, (h||'b4')::uuid, 'confirmed', now(), null),
         ((s||'a9')::uuid, (u||4)::uuid, (h||'a4')::uuid, 'confirmed', now() - interval '4 days', null);

live  := 'select coalesce(string_agg(right(session_id::text,2), '' '' order by session_id), ''none'') from public.signups where status <> ''cancelled'' and player_id = '''||u||'%s''';
claim := 'select (public.claim_seat('''||s||'%s'', '''||h||'%s'')).status::text';
arch  := 'select public.archive_player('''||u||'%s'')::text';
back  := 'select public.restore_player('''||u||'%s'')::text';
stat  := 'select case when archived_at is null then ''here'' else ''archived'' end from public.profiles where id = '''||u||'%s''';
msgs  := 'select coalesce(string_agg(kind||'' ''||state, '', '' order by created_at, kind), ''none'') from public.discord_messages where profile_id = '''||u||'%s''';
att   := 'select string_agg(right(display_name,1), '''' order by display_name) from public.attendance_list('''||s||'a9'')';
block := 'select coalesce(string_agg(campaign_name||coalesce(''/''||title,''''), '', ''), ''none'') from public.archive_blockers('''||u||'%s'')';

-- ---- who may, and refusals
perform pg_temp.t('a DM can''t archive', u||1, format(arch, 6), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a player can''t', u||5, format(arch, 6), 'ERR: NOT_ALLOWED');
perform pg_temp.t('anon can''t', 'anon', format(arch, 6), 'ERR: permission denied%');
perform pg_temp.t('a DM can''t preview', u||1, 'select count(*)::text from public.preview_archive('''||u||'6'')', 'ERR: NOT_ALLOWED');
perform pg_temp.t('...or see blockers', u||1, format(block, 6), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a DM can''t restore', u||1, format(back, 6), 'ERR: NOT_ALLOWED');
perform pg_temp.t('no direct update', u||6, 'update public.profiles set archived_at = now() where id = auth.uid() returning 1', 'ERR: permission denied%');
perform pg_temp.t('admin archiving self', u||9, format(arch, 9), 'ERR: NOT_A_PLAYER');
perform pg_temp.t('unknown person', u||9, 'select public.archive_player(gen_random_uuid())::text', 'ERR: PLAYER_NOT_FOUND');
perform pg_temp.t('restoring someone who isn''t archived', u||9, format(back, 6), 'ERR: NOT_ARCHIVED');

-- ---- archiving
insert into public.discord_messages(profile_id, kind, body) values ((u||4)::uuid, 'signup_opening', 'x');
perform pg_temp.t('preview', u||9, 'select string_agg(title||'' ''||signup_status, '', '') from public.preview_archive('''||u||'4'')', 'ZZ a1 confirmed, ZZ b1 confirmed');
perform pg_temp.t('attendance before', u||1, att, '45678');
perform pg_temp.t('4 is archived', u||9, format(arch, 4), '2');
perform pg_temp.t('it shows', 'postgres', format(stat, 4), 'archived');
perform pg_temp.t('by whom', 'postgres', 'select right(archived_by::text,1) from public.profiles where id = '''||u||'4''', '9');
perform pg_temp.t('upcoming places gone, the past one stays', 'postgres', format(live, 4), 'a9');
perform pg_temp.t('the seat went to the waitlist', 'postgres', 'select count(*)::text from public.signups su left join public.waitlist_offers o on o.signup_id = su.id where su.player_id = '''||u||'5'' and (su.status = ''confirmed'' or o.id is not null)', '1');
perform pg_temp.t('waiting message dropped, one about the places', 'postgres', format(msgs, 4), 'signup_opening expired, signup_removed pending');
perform pg_temp.t('its text', 'postgres', 'select body from public.discord_messages where kind = ''signup_removed'' and profile_id = '''||u||'4''', 'You no longer have a place in:%ZZ a1%ZZ b1%If you''d like to play again, just sign up.');
perform pg_temp.t('twice', u||9, format(arch, 4), 'ERR: ALREADY_ARCHIVED');
perform pg_temp.t('no places, no message', u||9, format(arch, 6), '0');
perform pg_temp.t('...none', 'postgres', format(msgs, 6), 'none');
perform pg_temp.t('attendance: 4 had a seat and stays, 6 goes', u||1, att, '4578');
perform pg_temp.t('4 can still be marked', u||1, 'select public.save_attendance('''||s||'a9'', array['''||u||'4'']::uuid[], ''{}'')::text', '');
perform pg_temp.t('6 still in the ban list', u||1, 'select count(*)::text from public.list_bannable_players() where id = '''||u||'6''', '1');
perform pg_temp.t('the public roster of a9 keeps 4', 'anon', 'select count(*)::text from public.session_roster where session_id = '''||s||'a9''', '1');

-- ---- messages
q := 'select (private.queue_discord_message('''||u||'%s'', ''%s'', ''x'') is not null)::text';
perform pg_temp.t('no message while archived', 'postgres', format(q, 6, 'signup_opening'), 'false');
perform pg_temp.t('except their own test', 'postgres', format(q, 6, 'test'), 'true');
perform pg_temp.t('others get theirs', 'postgres', format(q, 5, 'signup_opening'), 'true');
perform pg_temp.t('a DM gets DM messages', 'postgres', format(q, 1, 'dm_reminder'), 'true');
perform pg_temp.t('a player doesn''t', 'postgres', format(q, 5, 'dm_reminder'), 'false');

-- ---- coming back
perform pg_temp.t('6 signs up', u||6, format(claim, 'a2', 'a6'), 'confirmed');
perform pg_temp.t('6 is back', 'postgres', format(stat, 6), 'here');
perform pg_temp.t('4 is still archived after a refused signup', u||4, format(claim, 'a9', 'a4'), 'ERR: %');
perform pg_temp.t('...', 'postgres', format(stat, 4), 'archived');
perform pg_temp.t('admin restores 4', u||9, format(back, 4), '');
perform pg_temp.t('4 is back, without the seats', 'postgres', format(live, 4), 'a9');
perform pg_temp.t('archive 7', u||9, format(arch, 7), '0');
insert into public.characters(owner_id, name, campaign_id) values ((u||7)::uuid, 'ZZ import', (k||'a')::uuid);
perform pg_temp.t('an imported character doesn''t bring 7 back', 'postgres', format(stat, 7), 'archived');
perform pg_temp.t('7 adds one', u||7, 'insert into public.characters(name, campaign_id) values (''ZZ New7'', '''||k||'a'') returning name', 'ZZ New7');
perform pg_temp.t('7 is back', 'postgres', format(stat, 7), 'here');
update public.sessions set seat_cap = 1 where id = (s||'a2')::uuid;
perform pg_temp.t('archive 8', u||9, format(arch, 8), '0');
perform pg_temp.t('8 joins a waitlist', u||8, 'select (public.join_waitlist('''||s||'a2'', '''||h||'a8'')).status::text', 'waitlist');
perform pg_temp.t('8 is back', 'postgres', format(stat, 8), 'here');
perform pg_temp.t('archive 7 again', u||9, format(arch, 7), '0');
perform pg_temp.t('7 becomes a DM', u||9, 'select public.set_role('''||u||'7'', ''dm'')::text', 'dm');
perform pg_temp.t('...and is back', 'postgres', format(stat, 7), 'here');

-- ---- DMs
perform pg_temp.t('a DM must be a player first', u||9, format(arch, 1), 'ERR: NOT_A_PLAYER');
-- set_role() refuses this since 20261230010000; it can still be so from before.
update public.profiles set role = 'player' where id = (u||1)::uuid;
perform pg_temp.t('1 is a player with games', 'postgres', 'select role::text from public.profiles where id = '''||u||'1''', 'player');
perform pg_temp.t('still runs games', u||9, format(block, 1), 'ZZ Ar A, ZZ Ar A/ZZ a1, ZZ Ar A/ZZ a2');
perform pg_temp.t('so refused', u||9, format(arch, 1), 'ERR: STILL_A_DM');
update public.sessions set status = 'cancelled' where id = (s||'a1')::uuid;
perform pg_temp.t('a cancelled session doesn''t count', u||9, format(block, 1), 'ZZ Ar A, ZZ Ar A/ZZ a2');
update public.sessions set dm_id = (u||2)::uuid where id = (s||'a2')::uuid;
perform pg_temp.t('the campaign still has no other DM', u||9, format(block, 1), 'ZZ Ar A');
insert into public.campaign_staff(campaign_id, profile_id) values ((k||'a')::uuid, (u||2)::uuid);
perform pg_temp.t('with a co-DM it''s fine', u||9, format(block, 1), 'none');
delete from public.campaign_staff where campaign_id = (k||'a')::uuid and profile_id = (u||2)::uuid;
update public.campaigns set status_id = (select id from public.campaign_statuses where key = 'completed') where id = (k||'a')::uuid;
perform pg_temp.t('so is a completed campaign', u||9, format(block, 1), 'none');
perform pg_temp.t('1 is archived', u||9, format(arch, 1), '0');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

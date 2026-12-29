-- Player bans and character blocks: test for a hosted Supabase project (dev only).
-- Same shape as lower_seat_cap_test.sql: everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261229010100_bans_no_openings.
-- Cast: 1 a DM running A and B; 2 A's co-DM; 3 a DM elsewhere (campaign C);
-- 9 an admin; 4 to 8 players.
-- Sessions: a1 and a2 in A, b1 in B, c1 in C, ap in A and in the past.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009e';   -- + 1..9: accounts
  h text := 'a3000000-0000-4000-8000-0000000000';    -- + campaign (a, b, c) + 4..8: characters
  k text := 'a2000000-0000-4000-8000-0000000000e';   -- + a, b, c: campaigns
  s text := 'a4000000-0000-4000-8000-0000000000';    -- + a1, a2, b1, c1, a9: sessions
  ve uuid := 'a0000000-0000-4000-8000-0000000000e1';
  live text; claim text; ban text; lift text; bans text; msgs text;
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
  select (u||g)::uuid, 'zz-bn'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_bn_'||g,'provider_id','972'||g,'custom_claims',jsonb_build_object('global_name','ZZ Bn '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,9) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid);
update public.profiles set role = 'admin' where id = (u||9)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Ban Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select ('a1000000-0000-4000-8000-0000000000e'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,5) g;
insert into public.campaigns(id, name, type_id)
  select (k||x)::uuid, 'ZZ Ban '||upper(x), (select id from public.campaign_types where key = 'ongoing') from unnest(array['a','b','c']) x;
insert into public.campaign_staff(campaign_id, profile_id)
  values ((k||'a')::uuid, (u||1)::uuid), ((k||'b')::uuid, (u||1)::uuid), ((k||'a')::uuid, (u||2)::uuid), ((k||'c')::uuid, (u||3)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||x||g)::uuid, (u||g)::uuid, 'ZZ '||upper(x)||g, (k||x)::uuid
  from unnest(array['a','b','c']) x, generate_series(4,8) g where g < 8 or x = 'c';
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.id)::uuid, (k||left(x.id,1))::uuid, 'ZZ '||x.id, ve, ('a1000000-0000-4000-8000-0000000000e'||x.tb)::uuid,
         now() + x.d * interval '1 day', now() + x.d * interval '1 day' + interval '3 hours', x.cap, 'published',
         now() + least(x.d - 1, -1) * interval '1 day', now() + least(x.d - 1, -1) * interval '1 day'
  from (values ('a1',1,5,1), ('a2',2,6,4), ('b1',3,7,4), ('c1',4,8,4), ('a9',5,-3,4)) x(id,tb,d,cap);
-- a1: 4 has the only seat, 5 and 6 wait. 4 also sits in a2, b1, c1 and sat in a9.
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank)
  values ((s||'a1')::uuid, (u||4)::uuid, (h||'a4')::uuid, 'confirmed', now(), null),
         ((s||'a1')::uuid, (u||5)::uuid, (h||'a5')::uuid, 'waitlist', null, 1),
         ((s||'a1')::uuid, (u||6)::uuid, (h||'a6')::uuid, 'waitlist', null, 2),
         ((s||'a2')::uuid, (u||4)::uuid, (h||'a4')::uuid, 'confirmed', now(), null),
         ((s||'b1')::uuid, (u||4)::uuid, (h||'b4')::uuid, 'confirmed', now(), null),
         ((s||'c1')::uuid, (u||4)::uuid, (h||'c4')::uuid, 'confirmed', now(), null),
         ((s||'a9')::uuid, (u||4)::uuid, (h||'a4')::uuid, 'confirmed', now() - interval '4 days', null);
update public.profiles set notify_seats = false where id = (u||4)::uuid;

live  := 'select coalesce(string_agg(right(session_id::text,2), '' '' order by session_id), ''none'') from public.signups where status <> ''cancelled'' and player_id = '''||u||'%s''';
claim := 'select (public.claim_seat('''||s||'%s'', '''||h||'%s'')).status::text';
ban   := 'select public.ban_player('''||u||'%s'', ''%s'', %s, %s)::text';
lift  := 'select public.lift_ban((select id from public.list_bans() where player_name = ''ZZ Bn %s'' and scope = ''%s''))::text';
bans  := 'select coalesce(string_agg(player_name||''/''||scope||''/''||coalesce(reason,''-'')||''/''||coalesce(set_by_name,''-'')||''/''||can_lift, '', '' order by player_name, scope), ''none'') from public.list_bans() where player_name like ''ZZ Bn%''';
msgs  := 'select coalesce(string_agg(body, ''|'' order by created_at, body), ''none'') from public.discord_messages where kind = ''signup_removed'' and profile_id = '''||u||'%s''';

-- ---- who may ban
perform pg_temp.t('signed out', 'anon', format(ban, 4, 'global', 'null', 'null'), 'ERR: permission denied%');
perform pg_temp.t('a player can''t ban', u||5, format(ban, 4, 'all_of_dm', 'null', 'null'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a DM can''t ban in another''s campaign', u||3, format(ban, 4, 'campaign', quote_literal(k||'a'), 'null'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('a DM can''t ban everywhere', u||1, format(ban, 4, 'global', 'null', 'null'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('not yourself', u||1, format(ban, 1, 'all_of_dm', 'null', 'null'), 'ERR: CANNOT_BAN_SELF');
perform pg_temp.t('unknown scope', u||1, format(ban, 4, 'table', 'null', 'null'), 'ERR: BAN_INVALID');
perform pg_temp.t('campaign ban without a campaign', u||1, format(ban, 4, 'campaign', 'null', 'null'), 'ERR: BAN_INVALID');
perform pg_temp.t('reason too long', u||1, format(ban, 4, 'campaign', quote_literal(k||'a'), 'repeat(''x'', 501)'), 'ERR: REASON_TOO_LONG');
perform pg_temp.t('the table can''t be read', u||9, 'select count(*)::text from public.bans', 'ERR: permission denied%');
perform pg_temp.t('or written', u||1, 'insert into public.bans(player_name, scope) values (''x'', ''global'') returning ''ok''', 'ERR: permission denied%');
perform pg_temp.t('is_banned isn''t callable', u||4, 'select private.is_banned('''||u||4||''', '''||k||'a'')::text', 'ERR: permission denied%');

-- ---- who can be picked
perform pg_temp.t('DM: players of their campaigns', u||3, 'select string_agg(display_name||'':''||characters, '', '' order by display_name) from public.list_bannable_players()', 'ZZ Bn 4:ZZ C4, ZZ Bn 5:ZZ C5, ZZ Bn 6:ZZ C6, ZZ Bn 7:ZZ C7, ZZ Bn 8:ZZ C8');
perform pg_temp.t('DM: not a player from elsewhere', u||1, 'select count(*)::text from public.list_bannable_players() where id = '''||u||8||'''', '0');
perform pg_temp.t('admin: everyone else', u||9, 'select count(*)::text from public.list_bannable_players() where display_name like ''ZZ Bn%''', '8');
perform pg_temp.t('player: nobody', u||4, 'select count(*)::text from public.list_bannable_players()', '0');

-- ---- a ban from one campaign
perform pg_temp.t('preview', u||1, 'select string_agg(title||'' ''||signup_status, '', '' order by starts_at) from public.preview_ban('''||u||4||''', ''campaign'', '''||k||'a'')', 'ZZ a1 confirmed, ZZ a2 confirmed');
perform pg_temp.t('preview: not for a player', u||5, 'select count(*)::text from public.preview_ban('''||u||4||''', ''all_of_dm'')', 'ERR: NOT_ALLOWED');
perform pg_temp.t('ban: two places given up', u||1, format(ban, 4, 'campaign', quote_literal(k||'a'), quote_literal('Rude')), '2');
perform pg_temp.t('past game and other campaigns untouched', 'postgres', format(live, 4), 'a9 b1 c1');
perform pg_temp.t('past roster unchanged', 'anon', 'select count(*)::text from public.session_roster where session_id = '''||s||'a9''', '1');
perform pg_temp.t('the seat is offered to the next in line', 'postgres', 'select string_agg(right(su.player_id::text,1), '''') from public.waitlist_offers o join public.signups su on su.id = o.signup_id where o.outcome = ''open'' and o.session_id = '''||s||'a1''', '5');
perform pg_temp.t('one message, both games, though seat messages are off', 'postgres', format(msgs, 4), 'You no longer have a place in:'||chr(10)||'• ZZ a1 (%)'||chr(10)||'• ZZ a2 (%)'||chr(10)||'If you have questions, please contact an admin.');
perform pg_temp.t('the message doesn''t say ban, or why', 'postgres', 'select (body ~* ''ban|rude|ZZ Bn'')::text from public.discord_messages where kind = ''signup_removed'' and profile_id = '''||u||4||'''', 'false');
perform pg_temp.t('can''t sign up there', u||4, format(claim, 'a2', 'a4'), 'ERR: SIGNUP_UNAVAILABLE');
perform pg_temp.t('or join the waitlist', u||4, 'select (public.join_waitlist('''||s||'a1'', '''||h||'a4'')).status::text', 'ERR: SIGNUP_UNAVAILABLE');
perform pg_temp.t('or switch into it (and keeps the other seat)', 'postgres', 'update public.sessions set starts_at = (select starts_at from public.sessions where id = '''||s||'b1''), ends_at = (select ends_at from public.sessions where id = '''||s||'b1'') where id = '''||s||'a2'' returning ''moved''', 'moved');
perform pg_temp.t('switch refused', u||4, 'select (public.switch_seat((select id from public.signups where status = ''confirmed'' and session_id = '''||s||'b1''), '''||s||'a2'', '''||h||'a4'')).status::text', 'ERR: SIGNUP_UNAVAILABLE');
perform pg_temp.t('seat in B kept', 'postgres', format(live, 4), 'a9 b1 c1');
perform pg_temp.t('someone else can sign up', u||7, format(claim, 'a2', 'a7'), 'confirmed');
perform pg_temp.t('already banned', u||1, format(ban, 4, 'campaign', quote_literal(k||'a'), 'null'), 'ERR: ALREADY_BANNED');

-- ---- who sees it
perform pg_temp.t('the DM sees it', u||1, bans, 'ZZ Bn 4/campaign/Rude/ZZ Bn 1/true');
perform pg_temp.t('the co-DM doesn''t', u||2, bans, 'none');
perform pg_temp.t('another DM doesn''t', u||3, bans, 'none');
perform pg_temp.t('an admin does', u||9, bans, 'ZZ Bn 4/campaign/Rude/ZZ Bn 1/true');
perform pg_temp.t('the player doesn''t', u||4, bans, 'none');
perform pg_temp.t('the co-DM can''t lift it', u||2, 'select public.lift_ban('''||(select id from public.bans where player_id = (u||4)::uuid)||''')::text', 'ERR: BAN_NOT_FOUND');
perform pg_temp.t('nor the player', u||4, 'select public.lift_ban('''||(select id from public.bans where player_id = (u||4)::uuid)||''')::text', 'ERR: BAN_NOT_FOUND');
perform pg_temp.t('the DM can', u||1, format(lift, 4, 'campaign'), '');
perform pg_temp.t('nothing is given back', 'postgres', format(live, 4), 'a9 b1 c1');
perform pg_temp.t('but signing up works again', u||4, 'select (public.join_waitlist('''||s||'a1'', '''||h||'a4'')).status::text', 'waitlist');
perform pg_temp.t('the lifted ban is kept as history', 'postgres', 'select count(*)::text from public.bans where lifted_by = '''||u||1||'''', '1');

-- ---- all campaigns a DM runs
perform pg_temp.t('ban from A and B', u||1, format(ban, 4, 'all_of_dm', 'null', 'null'), '2');
perform pg_temp.t('C untouched', 'postgres', format(live, 4), 'a9 c1');
perform pg_temp.t('refused in B', u||4, format(claim, 'b1', 'b4'), 'ERR: SIGNUP_UNAVAILABLE');
insert into public.campaign_staff(campaign_id, profile_id) values ((k||'c')::uuid, (u||1)::uuid);
perform pg_temp.t('the DM joins C: refused there too', 'postgres', 'select private.is_banned('''||u||4||''', '''||k||'c'')::text', 'true');
perform pg_temp.t('a seat taken before that stays', 'postgres', format(live, 4), 'a9 c1');
delete from public.campaign_staff where campaign_id = (k||'c')::uuid and profile_id = (u||1)::uuid;
update public.profiles set role = 'player' where id = (u||1)::uuid;
perform pg_temp.t('the DM loses the role: the ban rests', 'postgres', 'select private.is_banned('''||u||4||''', '''||k||'b'')::text', 'false');
update public.profiles set role = 'dm' where id = (u||1)::uuid;

-- ---- everywhere
perform pg_temp.t('global ban', u||9, format(ban, 4, 'global', 'null', quote_literal('Serious')), '1');
perform pg_temp.t('only the past game is left', 'postgres', format(live, 4), 'a9');
perform pg_temp.t('refused in C', u||4, format(claim, 'c1', 'c4'), 'ERR: SIGNUP_UNAVAILABLE');
perform pg_temp.t('a DM sees the name, not the reason or who', u||3, bans, 'ZZ Bn 4/global/-/-/false');
perform pg_temp.t('an admin sees both', u||9, bans, 'ZZ Bn 4/all_of_dm/-/ZZ Bn 1/true, ZZ Bn 4/global/Serious/ZZ Bn 9/true');
perform pg_temp.t('a DM can''t lift it', u||3, format(lift, 4, 'global'), 'ERR: BAN_NOT_FOUND');

-- ---- a new account with the same Discord ID
update public.profiles set discord_id = null where id = (u||4)::uuid;
update public.bans set player_id = null where discord_id = '9724';
update public.profiles set discord_id = '9724' where id = (u||8)::uuid;
perform pg_temp.t('new account, same Discord ID: refused', u||8, format(claim, 'c1', 'c8'), 'ERR: SIGNUP_UNAVAILABLE');
perform pg_temp.t('the list still names them', u||9, 'select string_agg(distinct player_name, '','') from public.list_bans() where player_name like ''ZZ Bn%''', 'ZZ Bn 4');
perform pg_temp.t('an admin lifts it', u||9, format(lift, 4, 'global'), '');
perform pg_temp.t('and they can sign up', u||8, format(claim, 'c1', 'c8'), 'confirmed');

-- ---- someone waiting under a ban is skipped
update public.waitlist_offers set outcome = 'closed', closed_at = now() where session_id = (s||'a1')::uuid and outcome = 'open';
insert into public.bans(player_id, player_name, scope, campaign_id) values ((u||5)::uuid, 'ZZ Bn 5', 'campaign', (k||'a')::uuid);
perform private.advance_waitlist((s||'a1')::uuid);
perform pg_temp.t('the offer goes to 6, not 5', 'postgres', 'select string_agg(right(su.player_id::text,1), '''') from public.waitlist_offers o join public.signups su on su.id = o.signup_id where o.outcome = ''open'' and o.session_id = '''||s||'a1''', '6');

-- ---- "signup is open" messages
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('a5000000-0000-4000-8000-0000000000e'||g)::uuid, (k||'b')::uuid, date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('a5000000-0000-4000-8000-0000000000e'||g)::uuid, (u||p)::uuid, true from generate_series(1,4) g, unnest(array[6,7]) p;
update public.sessions set priority_open_at = now() - interval '1 hour', general_open_at = now() + interval '1 day' where id = (s||'b1')::uuid;
insert into public.bans(player_id, player_name, scope, campaign_id) values ((u||7)::uuid, 'ZZ Bn 7', 'campaign', (k||'b')::uuid);
perform private.send_signup_messages();
perform pg_temp.t('regular 6 is told, banned regular 7 isn''t', 'postgres', 'select string_agg(right(profile_id::text,1), '''' order by profile_id) from private.signup_notices where kind = ''signup_opening'' and session_id = '''||s||'b1''', '6');
update public.discord_messages set state = 'pending' where kind = 'signup_opening' and profile_id = (u||6)::uuid;
perform pg_temp.t('6 is banned before it goes out', u||1, format(ban, 6, 'campaign', quote_literal(k||'b'), 'null'), '0');
perform pg_temp.t('it is dropped', 'postgres', 'select string_agg(state, '','') from public.discord_messages where kind = ''signup_opening'' and profile_id = '''||u||6||'''', 'expired');
perform pg_temp.t('no place given up, no message', 'postgres', format(msgs, 6), 'none');

-- ---- blocking a character
perform pg_temp.t('preview: another DM', u||3, 'select count(*)::text from public.preview_character_block('''||h||'a7'')', 'ERR: NOT_ALLOWED');
perform pg_temp.t('preview', u||2, 'select string_agg(title||'' ''||signup_status, '', '') from public.preview_character_block('''||h||'a7'')', 'ZZ a2 confirmed');
perform pg_temp.t('another DM can''t block', u||3, 'select (public.set_character_dm_block('''||h||'a7'', true)).dm_blocked::text', 'ERR: NOT_ALLOWED');
perform pg_temp.t('the co-DM blocks', u||2, 'select (public.set_character_dm_block('''||h||'a7'', true)).dm_blocked::text', 'true');
perform pg_temp.t('the seat is given up', 'postgres', format(live, 7), 'none');
perform pg_temp.t('the player is told which character', 'postgres', format(msgs, 7), 'A DM blocked your character ZZ A7, so you no longer have a place in:'||chr(10)||'• ZZ a2 (%)'||chr(10)||'If you have questions, please contact the DM.');
perform pg_temp.t('refused with that character', u||7, format(claim, 'a2', 'a7'), 'ERR: CHARACTER_BLOCKED');
insert into public.characters(id, owner_id, name, campaign_id) values ((h||'d7')::uuid, (u||7)::uuid, 'ZZ New7', (k||'a')::uuid);
perform pg_temp.t('a new character can sign up', u||7, format(claim, 'a2', 'd7'), 'confirmed');
perform pg_temp.t('unblocking moves nobody', u||2, 'select (public.set_character_dm_block('''||h||'a7'', false)).dm_blocked::text', 'false');
perform pg_temp.t('the new character keeps the seat', 'postgres', format(live, 7), 'a2');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

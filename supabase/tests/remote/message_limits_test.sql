-- Limits on messages and a longest session: test for a hosted Supabase project
-- (dev only). Same shape as small_fixes_test.sql: everything rolls back, and the
-- "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261230080000_message_limits.
-- 1 and 9 are admins, 2 runs campaign A, 3 to 6 are players, 7 runs campaign B.
-- Everything happens at one instant, so waiting is done by changing told_at.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000f1';   -- + 1..9: accounts
  h text := 'f3000000-0000-4000-8000-00000000000';   -- + 3..6, 8: characters
  k text := 'f2000000-0000-4000-8000-00000000000';   -- + a, b, c: campaigns
  ve uuid := 'f0000000-0000-4000-8000-000000000001';
  ta text := 'f1000000-0000-4000-8000-00000000000';  -- + 1, 2: tables
  s1 text := 'f4000000-0000-4000-8000-000000000001';
  s2 text := 'f4000000-0000-4000-8000-000000000002';
  claim text; cancel text; seats text; moves text; notes text; form text;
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
  select (u||g)::uuid, 'zz-ml'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_ml_'||g,'provider_id','978'||g,'custom_claims',jsonb_build_object('global_name','ZZ Ml '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,9) g;
update public.profiles set waitlist_overnight = true where id::text like u||'%';
update public.profiles set role = 'admin' where id in ((u||1)::uuid, (u||9)::uuid);
update public.profiles set role = 'dm' where id in ((u||2)::uuid, (u||7)::uuid);
insert into public.venues(id, name, timezone) values (ve, 'ZZ Ml Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select (ta||g)::uuid, ve, 'ZZ T'||g from generate_series(1,2) g;
insert into public.campaigns(id, name, type_id)
  select (k||x)::uuid, 'ZZ Ml '||upper(x), (select id from public.campaign_types where key = 'ongoing') from unnest(array['a','b','c']) x;
insert into public.campaign_staff(campaign_id, profile_id) values
  ((k||'a')::uuid, (u||2)::uuid), ((k||'a')::uuid, (u||7)::uuid), ((k||'b')::uuid, (u||7)::uuid), ((k||'c')::uuid, (u||2)::uuid), ((k||'b')::uuid, (u||2)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ML'||g, (k||'a')::uuid from unnest(array[3,4,5,6,8]) g;
-- s1 starts in 45 minutes, past the cutoff; one seat. s2 is next month.
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  (s1::uuid, (k||'a')::uuid, 'ZZ One', ve, (ta||1)::uuid, (u||2)::uuid, now() + interval '45 minutes', now() + interval '4 hours', 1, 'published', now() - interval '1 day', now() - interval '1 day'),
  (s2::uuid, (k||'a')::uuid, 'ZZ Two', ve, (ta||2)::uuid, (u||2)::uuid, now() + interval '30 days', now() + interval '30 days 4 hours', 4, 'published', now() - interval '1 day', now() - interval '1 day');
delete from public.discord_messages where profile_id::text like u||'%';

claim  := 'select (public.claim_seat('''||s1||''', '''||h||'%s'', %s)).status::text';
cancel := 'select (public.cancel_signup((select id from public.signups where session_id = '''||s1||''' and player_id = auth.uid() and status = ''confirmed''))).status::text';
seats  := 'select count(*)||'' made, ''||count(*) filter (where state = ''pending'')||'' waiting'' from public.discord_messages where kind = ''waitlist_open_seat'' and profile_id::text like '''||u||'%''';
moves  := 'select coalesce(string_agg(state||'': ''||body, '' | '' order by body), ''none'') from public.discord_messages where kind = ''character_moved'' and state <> ''expired'' and profile_id = '''||u||'8''';
notes  := 'select count(*)::text from public.signup_notes n join public.signups su on su.id = n.signup_id where su.player_id = '''||u||'%s''';

-- ---- names and titles in messages ------------------------------------------------
perform pg_temp.t('line breaks become one space', 'postgres', 'select private.discord_plain(E''a\n\r\n\tb'')', 'a b');
perform pg_temp.t('also the Unicode ones', 'postgres', 'select private.discord_plain(''a''||chr(8232)||''b''||chr(8233)||''c''||chr(133)||''d'')', 'a b c d');
perform pg_temp.t('a web address isn''t a link', 'postgres', 'select private.discord_plain(''https://x.example/a'')', 'https:'||chr(8203)||'//x.example/a');
perform pg_temp.t('formatting is still escaped', 'postgres', 'select (private.discord_plain(''*a* [b](c)'') = ''\*a\* \[b\]\(c\)'')::text', 'true');
perform pg_temp.t('ordinary names unchanged', 'postgres', 'select private.discord_plain(''Zoë O''''Neil: 3/4 – "Ä"'')', 'Zoë O''Neil: 3/4 – "Ä"');

-- ---- open seats after the cutoff ---------------------------------------------------
perform pg_temp.t('3 takes the seat', u||3, format(claim, 3, 'null'), 'confirmed');
for i in 4..6 loop
  perform pg_temp.t(i||' waits', u||i, 'select (public.join_waitlist('''||s1||''', '''||h||i||''')).status::text', 'waitlist');
end loop;
perform pg_temp.t('3 cancels', u||3, cancel, 'cancelled');
perform pg_temp.t('all three are told', 'postgres', seats, '3 made, 3 waiting');
perform pg_temp.t('3 takes it back', u||3, format(claim, 3, 'null'), 'confirmed');
perform pg_temp.t('nobody heard yet: messages dropped', 'postgres', seats, '3 made, 0 waiting');
perform pg_temp.t('3 cancels again', u||3, cancel, 'cancelled');
perform pg_temp.t('so they are told right away', 'postgres', seats, '6 made, 3 waiting');
update public.discord_messages set state = 'sent', sent_at = now() where kind = 'waitlist_open_seat' and state = 'pending';
perform pg_temp.t('3 takes it back after the messages went out', u||3, format(claim, 3, 'null'), 'confirmed');
perform pg_temp.t('3 cancels a third time', u||3, cancel, 'cancelled');
perform pg_temp.t('too soon: nobody is told', 'postgres', seats, '6 made, 0 waiting');
perform private.advance_all_waitlists();
perform pg_temp.t('nor by the timer', 'postgres', seats, '6 made, 0 waiting');
update private.waitlist_announcements set told_at = now() - interval '10 minutes' where session_id = s1::uuid;
perform private.advance_all_waitlists();
perform pg_temp.t('after 10 minutes the timer tells them', 'postgres', seats, '9 made, 3 waiting');
perform private.advance_all_waitlists();
perform pg_temp.t('once', 'postgres', seats, '9 made, 3 waiting');
-- One of the three went out: the rest is dropped, and the 10 minutes count.
update public.discord_messages set state = 'sent', sent_at = now() where kind = 'waitlist_open_seat' and state = 'pending' and profile_id = (u||4)::uuid;
perform pg_temp.t('4 takes the seat', u||4, format(claim, 4, 'null'), 'confirmed');
perform pg_temp.t('5 and 6 no longer need to know', 'postgres', seats, '9 made, 0 waiting');
perform pg_temp.t('4 cancels', u||4, cancel, 'cancelled');
perform pg_temp.t('too soon again', 'postgres', seats, '9 made, 0 waiting');

-- ---- notes to the DM ------------------------------------------------------------------
for i in 1..5 loop
  perform pg_temp.t('note '||i, u||3, format(claim, 3, quote_literal('note '||i)), 'confirmed');
  perform pg_temp.t('cancel '||i, u||3, cancel, 'cancelled');
end loop;
perform pg_temp.t('a sixth note in the hour is refused', u||3, format(claim, 3, quote_literal('note 6')), 'ERR: TOO_MANY_NOTES');
perform pg_temp.t('without a note it works', u||3, format(claim, 3, 'null'), 'confirmed');
perform pg_temp.t('cancelling with a note is refused too', u||3, 'select (public.cancel_signup_with_note((select id from public.signups where session_id = '''||s1||''' and player_id = auth.uid() and status = ''confirmed''), ''bye'')).status::text', 'ERR: TOO_MANY_NOTES');
perform pg_temp.t('and the seat is kept', 'postgres', 'select count(*)::text from public.signups where session_id = '''||s1||''' and player_id = '''||u||'3'' and status = ''confirmed''', '1');
perform pg_temp.t('five notes arrived', 'postgres', format(notes, 3), '5');
perform pg_temp.t('another session has its own count', u||3, 'select (public.claim_seat('''||s2||''', '''||h||'3'', ''hello'')).status::text', 'confirmed');
perform pg_temp.t('another player too', u||5, 'select (public.claim_seat('''||s2||''', '''||h||'5'', ''hello'')).status::text', 'confirmed');
update public.signup_notes set sent_at = now() - interval '61 minutes' where body = 'note 1';
perform pg_temp.t('an hour later there is room for one', u||3, 'select (public.cancel_signup_with_note((select id from public.signups where session_id = '''||s1||''' and player_id = auth.uid() and status = ''confirmed''), ''bye'')).status::text', 'cancelled');

-- ---- moving a character more than once ----------------------------------------------------
form := 'select public.move_character('''||h||'8'', '''||k||'%s'')::text';
perform pg_temp.t('2 moves it from A to B', u||2, format(form, 'b'), '');
perform pg_temp.t('one message', 'postgres', moves, 'pending: Your character \*\*ML8\*\* was moved from ZZ Ml A to ZZ Ml B.');
perform pg_temp.t('and on to C', u||2, format(form, 'c'), '');
perform pg_temp.t('still one, for the whole way', 'postgres', moves, 'pending: Your character \*\*ML8\*\* was moved from ZZ Ml A to ZZ Ml C.');
perform pg_temp.t('and back to A', u||2, format(form, 'a'), '');
perform pg_temp.t('nothing to tell', 'postgres', moves, 'none');
perform pg_temp.t('to B again', u||2, format(form, 'b'), '');
update public.discord_messages set state = 'sent', sent_at = now() where kind = 'character_moved' and state = 'pending';
perform pg_temp.t('to C after the message went out', u||2, format(form, 'c'), '');
perform pg_temp.t('a second message, from B', 'postgres', moves, 'sent: %from ZZ Ml A to ZZ Ml B. | pending: %from ZZ Ml B to ZZ Ml C.');
perform pg_temp.t('the player moves it themselves', u||8, format(form, 'a'), '');
perform pg_temp.t('then a DM moves it', u||2, format(form, 'b'), '');
perform pg_temp.t('told about that move', 'postgres', 'select count(*)::text from public.discord_messages where kind = ''character_moved'' and state = ''pending'' and body like ''%from ZZ Ml A to ZZ Ml B.''', '1');
perform pg_temp.t('the list is private', u||1, 'select count(*)::text from private.character_move_notices', 'ERR: permission denied%');

-- ---- longest session --------------------------------------------------------------------------
form := 'insert into public.sessions(campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values ('''||k||'a'', ''ZZ long'', '''||ve||''', '''||ta||'1'', now() + interval ''60 days'', now() + interval ''60 days'' + interval ''%s'', 1, ''draft'', now(), now()) returning ''made''';
perform pg_temp.t('more than 24 hours refused', u||2, format(form, '24 hours 1 minute'), 'ERR: %sessions_longest%');
perform pg_temp.t('24 hours is fine', u||2, format(form, '24 hours'), 'made');

-- ---- messages for a role someone no longer has -------------------------------------------------
delete from public.discord_messages where profile_id::text like u||'%';
insert into public.discord_messages (profile_id, kind, body)
  select (u||p)::uuid, x, 'x' from unnest(array[9, 7]) p, unnest(array['new_user','app_problem','signup_dm','dm_reminder','dm_roster_change','signup_opening']) x;
form := 'select coalesce(string_agg(kind, '' '' order by kind), ''none'') from public.discord_messages where state = ''pending'' and profile_id = '''||u||'%s''';
perform pg_temp.t('admin 9 becomes a DM', u||1, 'select public.set_role('''||u||'9'', ''dm'')::text', 'dm');
perform pg_temp.t('no more messages for admins', 'postgres', format(form, 9), 'dm_reminder dm_roster_change signup_dm signup_opening');
perform pg_temp.t('and then a player', u||1, 'select public.set_role('''||u||'9'', ''player'')::text', 'player');
perform pg_temp.t('no more messages for DMs', 'postgres', format(form, 9), 'signup_opening');

delete from public.discord_messages where profile_id::text like u||'%';
insert into public.discord_messages (id, profile_id, kind, body) values
  ('f5000000-0000-4000-8000-000000000001', (u||7)::uuid, 'signup_dm', 'x'),
  ('f5000000-0000-4000-8000-000000000002', (u||7)::uuid, 'dm_reminder', 'x'),
  ('f5000000-0000-4000-8000-000000000003', (u||2)::uuid, 'signup_dm', 'x');
delete from private.signup_notices where session_id = s1::uuid;
insert into private.signup_notices(session_id, profile_id, game_date, kind, message_id) values
  (s1::uuid, (u||7)::uuid, current_date, 'signup_dm', 'f5000000-0000-4000-8000-000000000001'),
  (s1::uuid, (u||2)::uuid, current_date, 'signup_dm', 'f5000000-0000-4000-8000-000000000003');
insert into private.dm_reminders(session_id, profile_id, starts_at, roster, message_id)
  values (s1::uuid, (u||7)::uuid, now(), '{}', 'f5000000-0000-4000-8000-000000000002');
perform pg_temp.t('7 leaves another campaign', u||1, 'select public.remove_campaign_dm('''||k||'b'', '''||u||'7'')::text', '');
perform pg_temp.t('A''s messages stay', 'postgres', format(form, 7), 'dm_reminder signup_dm');
perform pg_temp.t('7 no longer runs A', u||1, 'select public.remove_campaign_dm('''||k||'a'', '''||u||'7'')::text', '');
perform pg_temp.t('messages about A are dropped', 'postgres', format(form, 7), 'none');
perform pg_temp.t('the other DM still gets theirs', 'postgres', format(form, 2), 'signup_dm');

-- ---- has the bot been removed? --------------------------------------------------------------------
delete from public.discord_messages;
form := 'select coalesce(string_agg(key, '' ''), ''none'') from private.find_problems() where key = ''bot_out''';
insert into public.discord_messages (profile_id, kind, body, state, last_error) select (u||g)::uuid, 'test', 'x', 'failed', 'discord_50278' from generate_series(3,5) g;
perform pg_temp.t('three failed test messages: no alarm', 'postgres', form, 'none');
update public.discord_messages set kind = 'signup_opening';
perform pg_temp.t('three other messages: alarm', 'postgres', form, 'bot_out');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

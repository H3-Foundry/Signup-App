-- "Sign up" buttons in the messages to regulars (migration 20261231235500_signup_buttons):
-- test for a hosted Supabase project (dev only). Everything rolls back, and the
-- "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- It runs the timer's own function, so real sessions are looked at too; what
-- that would queue is rolled back with the rest.
-- Cast: 1..8 regulars, 9 DM. 1 has one character; 2 two (and three it can't
-- use); 3 none; 4 six (five buttons); 5 a seat at the same time; 6..8 one each.
-- Sessions: 1 the one announced, 2 at the same time.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000c7';   -- + 1..9: accounts
  h text := 'c3000000-0000-4000-8000-0000000000';    -- + player, number: characters
  a uuid := 'c2000000-0000-4000-8000-0000000000c1';
  a2 uuid := 'c2000000-0000-4000-8000-0000000000c2'; -- another campaign
  ve uuid := 'c0000000-0000-4000-8000-0000000000c1';
  tb text := 'c1000000-0000-4000-8000-0000000000c';  -- + 1, 2: tables
  s text := 'c4000000-0000-4000-8000-0000000000c';   -- + 1, 2: sessions
  seat text := 'select coalesce((select g.status || '' '' || ch.name from public.signups g join public.characters ch on ch.id = g.character_id where g.session_id = ''c4000000-0000-4000-8000-0000000000c%s'' and g.player_id = ''00000000-0000-4000-8000-000000000c7%s'' order by (g.status = ''cancelled''), g.created_at desc limit 1), ''none'')';
  rem text := 'select coalesce(string_agg(body, ''|''), ''none'') from public.claim_button_removals(50) where id = pg_temp.msg(%s)';
  btn text := 'select pg_temp.labels(private.buttons_to_send(pg_temp.msg(%s)))';
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;
  -- A player's newest message to regulars, or of one kind.
  execute $cf$create function pg_temp.msg(p_player int, p_kind text default 'signup_%') returns uuid language sql as $f$
    select m.id from public.discord_messages m join private.signup_notices n on n.message_id = m.id
    where m.profile_id = ('00000000-0000-4000-8000-000000000c7' || p_player)::uuid and m.kind like p_kind
    order by n.game_date desc, n.kind desc limit 1 $f$$cf$;
  execute $cf$create function pg_temp.labels(p jsonb) returns text language sql as $f$
    select coalesce((select string_agg(c ->> 'label', '/' order by o) from jsonb_array_elements(p #> '{0,components}') with ordinality x(c, o)), 'no buttons') $f$$cf$;
  -- Taps a button: the buttons left, then the text. p_char: the character's number.
  execute $cf$create function pg_temp.tap(p_player int, p_action text, p_char int default 1, p_by int default null, p_kind text default 'signup_%') returns text language plpgsql as $f$
declare j jsonb;
begin
  j := public.answer_signup_message(pg_temp.msg(p_player, p_kind), '978' || coalesce(p_by, p_player), p_action,
    ('c3000000-0000-4000-8000-0000000000' || p_player || p_char)::uuid);
  return pg_temp.labels(j -> 'components') || ': ' || (j ->> 'content');
end $f$$cf$;
  -- As if the sender had delivered everything that has buttons.
  execute $cf$create function pg_temp.deliver() returns void language sql as $f$
    update public.discord_messages m set state = 'sent', sent_at = now() from private.message_buttons b
      where b.message_id = m.id and m.state = 'pending' and m.profile_id::text like '00000000-0000-4000-8000-000000000c7%';
    update private.message_buttons b set channel_id = 'c', discord_message_id = 'm', next_attempt_at = now()
      from public.discord_messages m where b.message_id = m.id and m.state = 'sent' and b.discord_message_id is null
      and m.profile_id::text like '00000000-0000-4000-8000-000000000c7%'; $f$$cf$;

-- ---- fixtures ------------------------------------------------------------------
delete from private.settings where key = 'discord_buttons';
insert into private.settings (key, value) values ('discord_buttons', 'on');
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-sb'||g||'@example.invalid', jsonb_build_object('full_name','zz_sb_'||g,'provider_id','978'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,9) g;
update public.profiles set role = 'dm' where id = (u||9)::uuid;
update public.profiles set notify_openings = true, notify_seats = true, waitlist_auto_seat = false, waitlist_overnight = true where id::text like u||'_';
insert into public.venues(id, name, timezone) values (ve, 'ZZ SB Hall', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select (tb||g)::uuid, ve, 'ZZ T'||g from generate_series(1,2) g;
insert into public.campaigns(id, name, type_id) select x, 'ZZ SB '||x, t.id from public.campaign_types t, unnest(array[a, a2]) x where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (a, (u||9)::uuid);
insert into public.characters(id, owner_id, name, campaign_id) select (h||g||1)::uuid, (u||g)::uuid, 'SB'||g, a from unnest(array[1,2,4,5,6,7,8]) g;
insert into public.characters(id, owner_id, name, campaign_id, active, dm_blocked) values
  ((h||22)::uuid, (u||2)::uuid, 'A_Mira', a, true, false),
  ((h||23)::uuid, (u||2)::uuid, 'Retired', a, false, false),
  ((h||24)::uuid, (u||2)::uuid, 'Blocked', a, true, true),
  ((h||25)::uuid, (u||2)::uuid, 'Elsewhere', a2, true, false);
insert into public.characters(id, owner_id, name, campaign_id) select (h||4||g)::uuid, (u||4)::uuid, 'Four'||g, a from generate_series(2,6) g;
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('c5000000-0000-4000-8000-0000000000c'||g)::uuid, a, date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('c5000000-0000-4000-8000-0000000000c'||g)::uuid, (u||p)::uuid, true from generate_series(1,4) g, generate_series(1,8) p;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  ((s||1)::uuid, a, 'ZZ One', ve, (tb||1)::uuid, (u||9)::uuid, now() + interval '10 days', now() + interval '10 days 3 hours', 3, 'published', now() - interval '1 hour', now() + interval '1 day'),
  ((s||2)::uuid, a, 'ZZ Two', ve, (tb||2)::uuid, null, now() + interval '10 days 1 hour', now() + interval '10 days 4 hours', 4, 'published', '2025-01-01', '2025-01-01');
insert into private.signup_notice_rounds values ((s||2)::uuid, (now() at time zone 'America/Chicago' + interval '10 days 1 hour')::date, true);
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values ((s||2)::uuid, (u||5)::uuid, (h||51)::uuid, 'confirmed', now());
perform private.send_signup_messages();

-- ---- 1. which buttons ---------------------------------------------------------------
perform pg_temp.t('one character: one button', format(btn, 1), 'Sign up as SB1');
perform pg_temp.t('two: one each; not inactive, blocked or elsewhere', format(btn, 2), 'Sign up as A_Mira/Sign up as SB2');
perform pg_temp.t('no character: none', format(btn, 3), 'no buttons');
perform pg_temp.t('six: the first five by name', format(btn, 4), 'Sign up as Four2/Sign up as Four3/Sign up as Four4/Sign up as Four5/Sign up as Four6');
insert into public.signups(session_id, player_id, character_id, status, cancelled_at, created_at) values
  ((s||2)::uuid, (u||4)::uuid, (h||41)::uuid, 'cancelled', now(), now() - interval '9 days'),
  ((s||2)::uuid, (u||4)::uuid, (h||45)::uuid, 'cancelled', now(), now() - interval '2 days');
perform pg_temp.t('the ones used last come first', format(btn, 4), 'Sign up as Four5/Sign up as SB4/Sign up as Four2/Sign up as Four3/Sign up as Four4');
update public.characters set active = false where id = (h||46)::uuid;
perform pg_temp.t('five: five', format(btn, 4), '%/%/%/%/%');
update public.characters set name = repeat('x', 64) where id = (h||11)::uuid;
perform pg_temp.t('Discord''s limits: 80 and 100 characters', 'select (max(length(c ->> ''label'')) || '' '' || max(length(c ->> ''custom_id''))) from jsonb_array_elements(private.signup_buttons(pg_temp.msg(1), true) #> ''{0,components}'') c', '71 78');
update public.characters set name = 'SB1' where id = (h||11)::uuid;
perform pg_temp.t('it goes out with them, and a line about other characters', 'select pg_temp.labels(components) || right(body, 79) from public.claim_discord_messages(50) where discord_id = ''9781''', E'Sign up as SB1\n\nOr just tap below. To sign up with a different character, use the link above.');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where id = pg_temp.msg(1);
perform pg_temp.t('the "turn off" line: not in the text, but last, below the buttons', 'select (body like ''%turn these%'') || '' '' || jsonb_array_length(components) || '' '' || (components #>> ''{0,type}'') || '' '' || (components #>> ''{1,type}'') || '' '' || (components #>> ''{2,content}'') from public.claim_discord_messages(50) where discord_id = ''9781''', 'false 3 1 14 You can turn these messages off on your profile.');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where id = pg_temp.msg(1);
update private.settings set value = 'off' where key = 'discord_buttons';
perform pg_temp.t('without buttons: last in the text, after a blank line', 'select coalesce(components::text, ''none'') || right(body, 50) from public.claim_discord_messages(50) where discord_id = ''9781''', E'none\n\nYou can turn these messages off on your profile.');
update private.settings set value = 'on' where key = 'discord_buttons';
perform pg_temp.t('a message without that line: nothing below the buttons', 'select private.below_buttons(''x'')::text || private.spaced_body(''x'')', '[]x');
perform pg_temp.t('the DM''s message has none', format('select count(*)::text from private.message_buttons b join public.discord_messages m on m.id = b.message_id where m.profile_id = %L', u||9), '0');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where profile_id::text like u||'_' and state = 'sending';

-- ---- 2. waiting for the morning: text and buttons agree ---------------------------------
update public.sessions set seat_cap = 1, starts_at = starts_at + interval '5 minutes' where id = (s||1)::uuid;
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values ((s||1)::uuid, (u||6)::uuid, (h||61)::uuid, 'confirmed', now());
perform private.send_signup_messages();
perform pg_temp.t('filled up meanwhile: the text says so', 'select body from public.discord_messages where id = pg_temp.msg(1)', '%already full%Join the waitlist %');
perform pg_temp.t('...and the buttons', format(btn, 2), 'Join the waitlist as A_Mira/Join the waitlist as SB2');
perform pg_temp.t('...and the new time', 'select private.buttons_work(pg_temp.msg(1))::text', 'true');
perform pg_temp.t('6 signed up: their message is dropped', 'select state from public.discord_messages where id = pg_temp.msg(6)', 'expired');
delete from public.signups where session_id = (s||1)::uuid;
update public.sessions set seat_cap = 3 where id = (s||1)::uuid;
perform private.send_signup_messages();
perform pg_temp.t('free again: back to signing up', 'select pg_temp.labels(private.buttons_to_send(m.id)) || m.body from public.discord_messages m where m.id = pg_temp.msg(1)', 'Sign up as SB1%sign up now%Sign up %');
perform pg_temp.deliver();
perform pg_temp.t('the buttons stay on', format(rem, 1), 'none');

-- ---- 3. who may tap ------------------------------------------------------------------------
perform pg_temp.t('somebody else: nothing happens', 'select pg_temp.tap(1, ''signup'', 1, 2)', 'no buttons: These buttons don''t work any more.');
perform pg_temp.t('...nobody signed up', format(seat, 1, 1), 'none');
perform pg_temp.t('unknown action', 'select pg_temp.tap(1, ''take'')', 'ERR: BAD_ACTION');
perform pg_temp.t('the waitlist''s function doesn''t take it', 'select public.answer_waitlist_message(pg_temp.msg(1), ''9781'', ''take'') ->> ''content''', 'These buttons don''t work any more.');
perform pg_temp.t('somebody else''s character', format('select public.answer_signup_message(pg_temp.msg(1), ''9781'', ''signup'', %L) ->> ''content''', h||21), '%**Your character for this game isn''t active any more.**');
perform pg_temp.t('...nothing happened', format(seat, 1, 1), 'none');

-- ---- 4. signing up ----------------------------------------------------------------------------
perform pg_temp.t('1 signs up', 'select pg_temp.tap(1, ''signup'')', 'no buttons: You have a seat in "ZZ One" (%) as SB1.%See or cancel your signup%');
perform pg_temp.t('...seated', format(seat, 1, 1), 'confirmed SB1');
perform pg_temp.t('...signed in as nobody afterwards', 'select coalesce(auth.uid()::text, ''nobody'')', 'nobody');
perform pg_temp.t('a second tap changes nothing', 'select pg_temp.tap(1, ''signup'')', 'no buttons: You have a seat in "ZZ One" (%');
update private.message_buttons set next_attempt_at = now() where message_id = pg_temp.msg(1);
perform pg_temp.t('the answer is written once more', format(rem, 1), 'You have a seat in "ZZ One" (%');
perform pg_temp.t('a character that can''t', 'select pg_temp.tap(2, ''signup'', 4)', 'Sign up as A\_Mira/Sign up as SB2: You can sign up now%**A DM blocked your character, so it can''t sign up. Contact the DM.**');
perform pg_temp.t('2 picks the second character', 'select pg_temp.tap(2, ''signup'', 2)', 'no buttons: You have a seat in "ZZ One" (%) as A\\\_Mira.%');
perform pg_temp.t('...that one is seated', format(seat, 1, 2), 'confirmed A\_Mira');

-- ---- 5. a seat at the same time ------------------------------------------------------------------
perform pg_temp.t('5: asked first', 'select pg_temp.tap(5, ''signup'')', 'Switch/Keep my other seat: You can sign up now%Switch games?%"ZZ Two"%');
perform pg_temp.t('...nothing changed yet', format(seat, 1, 5), 'none');
perform pg_temp.t('...the buttons carry the character', format('select (private.signup_switch_buttons(pg_temp.msg(5), %L) #>> ''{0,components,0,custom_id}'') = ''swap:'' || pg_temp.msg(5) || '':'' || %L', h||51, h||51), 'true');
perform pg_temp.t('...and stay', format(rem, 5), 'none');
perform pg_temp.t('switch', 'select pg_temp.tap(5, ''swap'')', 'no buttons: You have a seat in "ZZ One" (%) as SB5. You gave up your seat in "ZZ Two".%');
perform pg_temp.t('...seated in One', format(seat, 1, 5), 'confirmed SB5');
perform pg_temp.t('...not in Two', format(seat, 2, 5), 'cancelled SB5');

-- ---- 6. the table is full now ------------------------------------------------------------------------
perform pg_temp.t('7 is too late: offered the waitlist', 'select pg_temp.tap(7, ''signup'')', 'Join the waitlist as SB7: You can sign up now%**Sorry, this session is full now. You can join the waitlist.**');
perform pg_temp.t('...not put on it without asking', format(seat, 1, 7), 'none');
perform pg_temp.t('joins', 'select pg_temp.tap(7, ''wait'')', 'no buttons: You''re number 1 on the waitlist for "ZZ One" (%) as SB7.%See your place or leave the waitlist%');
perform pg_temp.t('...waiting', format(seat, 1, 7), 'waitlist SB7');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values ((s||2)::uuid, (u||8)::uuid, (h||81)::uuid, 'confirmed', now());
perform pg_temp.t('8 has a seat in Two: isn''t asked to switch to a full table', 'select pg_temp.tap(8, ''signup'')', 'Join the waitlist as SB8: %full now. You kept your other seat. You can join the waitlist.**');
perform pg_temp.t('...a switch is refused too', 'select pg_temp.tap(8, ''swap'')', 'Join the waitlist as SB8: %You kept your other seat.%');
perform pg_temp.t('...still in Two', format(seat, 2, 8), 'confirmed SB8');
update public.sessions set seat_cap = 5 where id = (s||1)::uuid;  -- 7 gets an offer, one seat is left
perform pg_temp.t('a seat opened before joining: sign up instead', 'select pg_temp.tap(8, ''wait'')', 'Sign up as SB8: %**A seat just opened, so you can sign up instead of waiting.**');
perform pg_temp.t('asked, and keeps the other seat', 'select pg_temp.tap(8, ''signup'') || pg_temp.tap(8, ''stay'')', 'Switch/Keep my other seat: %no buttons: You kept your seat in "ZZ Two" and didn''t sign up for "ZZ One" (%If you change your mind%');
perform pg_temp.t('...still in Two', format(seat, 2, 8), 'confirmed SB8');
perform pg_temp.t('...not in One', format(seat, 1, 8), 'none');

-- ---- 7. on the site, the reminder, and a moved game --------------------------------------------------------
update public.sessions set general_open_at = now() - interval '1 minute' where id = (s||1)::uuid;
perform private.send_signup_messages();
perform pg_temp.t('the reminder has them too', 'select pg_temp.labels(private.buttons_to_send(pg_temp.msg(4, ''signup_reminder'')))', 'Sign up as Four5/%');
perform pg_temp.deliver();
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values ((s||1)::uuid, (u||4)::uuid, (h||43)::uuid, 'confirmed', now());
perform pg_temp.t('4 signed up on the site: off both messages', 'select count(*)::text from public.claim_button_removals(50) where id in (pg_temp.msg(4, ''signup_opening''), pg_temp.msg(4, ''signup_reminder''))', '2');
perform pg_temp.t('...a tap before that says so', 'select pg_temp.tap(4, ''signup'', 1, null, ''signup_opening'')', 'no buttons: You have a seat in "ZZ One" (%) as Four3.%');
delete from public.signups where session_id = (s||1)::uuid and player_id = (u||6)::uuid;
update public.sessions set seat_cap = 9 where id = (s||1)::uuid;
insert into public.characters(id, owner_id, name, campaign_id) values ((h||31)::uuid, (u||3)::uuid, 'SB3', a);
update public.sessions set starts_at = starts_at + interval '1 hour', ends_at = ends_at + interval '1 hour' where id = (s||1)::uuid;
perform pg_temp.t('moved: the old message''s buttons must go', format(rem, 3), 'Reminder: %');
perform pg_temp.t('...a tap before that says so', 'select pg_temp.tap(3, ''signup'')', 'no buttons: This game has moved. It''s now "ZZ One" (%Sign up %');
perform pg_temp.t('...and doesn''t sign up', format(seat, 1, 3), 'none');
update private.message_buttons b set starts_at = x.starts_at, final_body = null from public.sessions x where x.id = b.session_id and b.message_id = pg_temp.msg(3);
update public.sessions set status = 'cancelled' where id = (s||1)::uuid;
perform pg_temp.t('cancelled: refused, no buttons', 'select pg_temp.tap(3, ''signup'')', 'no buttons: %**This session isn''t open for signups.**');

-- ---- 8. permissions ---------------------------------------------------------------------------------------------
perform pg_temp.t('players and visitors can''t call any of it', $q$select count(*)::text from pg_proc p, unnest(array['anon', 'authenticated']) x
  where p.proname in ('answer_signup_message', 'answer_waitlist_message', 'signup_buttons', 'button_characters', 'tap_line', 'signup_switch_buttons', 'refresh_signup_messages', 'clashing_signup', 'tap_refusal', 'buttons_work', 'buttons_to_send')
    and has_function_privilege(x, p.oid, 'execute')$q$, '0');
perform pg_temp.t('the tap function can', $q$select has_function_privilege('service_role', 'public.answer_signup_message(uuid, text, text, uuid)', 'execute')::text$q$, 'true');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

-- Buttons in the Discord waitlist messages (migrations 20261231230000_discord_buttons and
-- 20261231233000_button_spacing; the link's words: 20261231235800_link_wording):
-- test for a hosted Supabase project (dev only). Everything rolls back, and the
-- "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Cast: 1..6 players, 7 DM. Sessions: 1 cap 1, 2 at the same time as 1,
-- 3 starts in 30 minutes (first come, first served), 4 cap 2 (gets lowered).
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000b7';   -- + 1..7: accounts
  h text := 'b3000000-0000-4000-8000-0000000000b';   -- + 1..6: characters
  a uuid := 'b2000000-0000-4000-8000-0000000000b1';
  ve uuid := 'b0000000-0000-4000-8000-0000000000b1';
  tb text := 'b1000000-0000-4000-8000-0000000000b';  -- + 1..4: tables
  s text := 'b4000000-0000-4000-8000-0000000000b';   -- + 1..4: sessions
  seat text := 'select coalesce((select status::text from public.signups where session_id = ''b4000000-0000-4000-8000-0000000000b%s'' and player_id = ''00000000-0000-4000-8000-000000000b7%s'' order by created_at desc limit 1), ''none'')';
  rem text := 'select coalesce(string_agg(body, ''|''), ''none'') from public.claim_button_removals(50) where id = pg_temp.msg(%s, %L)';
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;
  -- A player's newest message of a kind.
  execute $cf$create function pg_temp.msg(p_player int, p_kind text) returns uuid language sql as $f$
    select m.id from public.discord_messages m join private.message_buttons b on b.message_id = m.id
    where m.profile_id = ('00000000-0000-4000-8000-000000000b7' || p_player)::uuid and m.kind = p_kind
    order by m.created_at desc, (b.final_body is null) desc, (m.state = 'expired') limit 1 $f$$cf$;
  -- Taps a button: "action labels" of the buttons left, then the text.
  execute $cf$create function pg_temp.tap(p_player int, p_kind text, p_action text, p_by int default null) returns text language plpgsql as $f$
declare j jsonb;
begin
  j := public.answer_waitlist_message(pg_temp.msg(p_player, p_kind), '977' || coalesce(p_by, p_player), p_action);
  return coalesce((select string_agg(c ->> 'label', '/') from jsonb_array_elements(j #> '{components,0,components}') c), 'no buttons')
      || ': ' || (j ->> 'content');
end $f$$cf$;
  -- Runs a statement as a signed-in player.
  execute $cf$create function pg_temp.act(p_player int, p_sql text) returns void language plpgsql as $f$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-4000-8000-000000000b7' || p_player, 'role', 'authenticated')::text, true);
  execute p_sql;
  perform set_config('request.jwt.claims', '', true);
end $f$$cf$;
  -- As if the sender had delivered everything that has buttons.
  execute $cf$create function pg_temp.deliver() returns void language sql as $f$
    update public.discord_messages m set state = 'sent', sent_at = now() from private.message_buttons b
      where b.message_id = m.id and m.state = 'pending' and m.profile_id::text like '00000000-0000-4000-8000-000000000b7%';
    update private.message_buttons b set channel_id = 'c', discord_message_id = 'm', next_attempt_at = now()
      from public.discord_messages m where b.message_id = m.id and m.state = 'sent' and b.discord_message_id is null
      and m.profile_id::text like '00000000-0000-4000-8000-000000000b7%'; $f$$cf$;

-- ---- fixtures ------------------------------------------------------------------
delete from private.settings where key = 'discord_buttons';
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-db'||g||'@example.invalid', jsonb_build_object('full_name','zz_db_'||g,'provider_id','977'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,7) g;
update public.profiles set role = 'dm' where id = (u||7)::uuid;
update public.profiles set waitlist_overnight = true, waitlist_auto_seat = false, notify_seats = true where id::text like u||'_';
insert into public.venues(id, name, timezone) values (ve, 'ZZ DB Hall', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select (tb||g)::uuid, ve, 'ZZ T'||g from generate_series(1,4) g;
insert into public.campaigns(id, name, type_id) select a, 'ZZ DB A', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (a, (u||7)::uuid);
insert into public.characters(id, owner_id, name, campaign_id) select (h||g)::uuid, (u||g)::uuid, 'DB'||g, a from generate_series(1,6) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  ((s||1)::uuid, a, 'ZZ One', ve, (tb||1)::uuid, (u||7)::uuid, now() + interval '10 days', now() + interval '10 days 3 hours', 1, 'published', '2025-01-01', '2025-01-01'),
  ((s||2)::uuid, a, 'ZZ Two', ve, (tb||2)::uuid, null, now() + interval '10 days 1 hour', now() + interval '10 days 4 hours', 4, 'published', '2025-01-01', '2025-01-01'),
  ((s||3)::uuid, a, 'ZZ Three', ve, (tb||3)::uuid, null, now() + interval '30 minutes', now() + interval '4 hours', 1, 'published', '2025-01-01', '2025-01-01'),
  ((s||4)::uuid, a, 'ZZ Four', ve, (tb||4)::uuid, null, now() + interval '20 days', now() + interval '20 days 3 hours', 2, 'published', '2025-01-01', '2025-01-01');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank) values
  ((s||1)::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||1)::uuid, (u||2)::uuid, (h||2)::uuid, 'waitlist', null, 1),
  ((s||1)::uuid, (u||3)::uuid, (h||3)::uuid, 'waitlist', null, 2),
  ((s||1)::uuid, (u||4)::uuid, (h||4)::uuid, 'waitlist', null, 3),
  ((s||1)::uuid, (u||5)::uuid, (h||5)::uuid, 'waitlist', null, 4),
  ((s||2)::uuid, (u||3)::uuid, (h||3)::uuid, 'confirmed', now(), null),
  ((s||2)::uuid, (u||4)::uuid, (h||4)::uuid, 'confirmed', now(), null);

-- ---- 1. sending ----------------------------------------------------------------
update public.sessions set seat_cap = 2 where id = (s||1)::uuid;  -- 2 gets an offer
perform pg_temp.t('an offer has buttons', 'select kind from private.message_buttons where message_id = pg_temp.msg(2, ''waitlist_offer'')', 'offer');
perform pg_temp.t('the link doesn''t repeat the buttons', 'select body from public.discord_messages where id = pg_temp.msg(2, ''waitlist_offer'')', '%
See the session %');
perform pg_temp.t('not switched on: no extra line', 'select count(*)::text from public.claim_discord_messages(50) where body like ''%tap below%''', '0');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where profile_id = (u||2)::uuid;
perform pg_temp.t('not switched on: sent without', 'select coalesce(components::text, ''none'') from public.claim_discord_messages(50) where discord_id = ''9772''', 'none');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where profile_id = (u||2)::uuid;
insert into private.settings (key, value) values ('discord_buttons', 'on');
perform pg_temp.t('switched on: sent with both buttons', 'select (components #>> ''{0,components,0,label}'') || ''/'' || (components #>> ''{0,components,1,label}'') || '' '' || (components #>> ''{0,components,0,custom_id}'' = ''take:'' || id) from public.claim_discord_messages(50) where discord_id = ''9772''', 'Take the seat/No thanks true');
update public.discord_messages set state = 'pending', attempts = 0, next_attempt_at = now() where profile_id = (u||2)::uuid;
perform pg_temp.t('...with a line between the link and the buttons', 'select right(body, 20) from public.claim_discord_messages(50) where discord_id = ''9772''', E'\n\nOr just tap below:');
perform pg_temp.t('sent: its place in Discord is kept', 'select public.finish_discord_message(pg_temp.msg(2, ''waitlist_offer''), 1::smallint, ''sent'', null, null, ''c1'', ''m1'')::text', 'true');
perform pg_temp.t('...in the database', 'select channel_id || discord_message_id from private.message_buttons where message_id = pg_temp.msg(2, ''waitlist_offer'')', 'c1m1');
perform pg_temp.t('an open offer keeps its buttons', format(rem, 2, 'waitlist_offer'), 'none');

-- ---- 2. who may tap ------------------------------------------------------------
perform pg_temp.t('somebody else: nothing happens', 'select pg_temp.tap(2, ''waitlist_offer'', ''take'', 3)', 'no buttons: These buttons don''t work any more.');
perform pg_temp.t('...2 is still waiting', format(seat, 1, 2), 'waitlist');
perform pg_temp.t('unknown action', 'select pg_temp.tap(2, ''waitlist_offer'', ''drop'')', 'ERR: BAD_ACTION');

-- ---- 3. take, and no thanks ----------------------------------------------------
perform pg_temp.t('2 takes the seat', 'select pg_temp.tap(2, ''waitlist_offer'', ''take'')', 'no buttons: You have a seat in "ZZ One" (%');
perform pg_temp.t('...seated', format(seat, 1, 2), 'confirmed');
perform pg_temp.t('...accepted', 'select outcome from public.waitlist_offers where message_id = pg_temp.msg(2, ''waitlist_offer'')', 'accepted');
perform pg_temp.t('...signed in as nobody afterwards', 'select coalesce(auth.uid()::text, ''nobody'')', 'nobody');
perform pg_temp.t('a second tap changes nothing', 'select pg_temp.tap(2, ''waitlist_offer'', ''no'')', 'no buttons: You have a seat in "ZZ One" (%');
perform pg_temp.t('...still seated', format(seat, 1, 2), 'confirmed');
perform pg_temp.t('the answer isn''t written again at once', format(rem, 2, 'waitlist_offer'), 'none');
update private.message_buttons set next_attempt_at = now() where message_id = pg_temp.msg(2, 'waitlist_offer');
perform pg_temp.t('...but a little later, with the answer', format(rem, 2, 'waitlist_offer'), 'You have a seat in "ZZ One" (%');
perform pg_temp.t('an outdated result is ignored', 'select public.finish_button_removal(pg_temp.msg(2, ''waitlist_offer''), 1::smallint, ''sent'')::text', 'false');
perform pg_temp.t('the right one is recorded', 'select public.finish_button_removal(pg_temp.msg(2, ''waitlist_offer''), 2::smallint, ''sent'')::text', 'true');

-- ---- 4. a seat at the same time ------------------------------------------------
perform pg_temp.act(2, format('select public.cancel_signup(id) from public.signups where session_id = %L and player_id = %L', s||1, u||2));
perform pg_temp.deliver();
perform pg_temp.t('3 is next, and has a seat in Two', 'select outcome from public.waitlist_offers where message_id = pg_temp.msg(3, ''waitlist_offer'')', 'open');
perform pg_temp.t('take: asked first', 'select pg_temp.tap(3, ''waitlist_offer'', ''take'')', 'Switch/Keep my other seat: A seat has opened in "ZZ One"%Switch games?%"ZZ Two"%');
perform pg_temp.t('...nothing changed yet', format(seat, 1, 3), 'waitlist');
perform pg_temp.t('...and the buttons stay', format(rem, 3, 'waitlist_offer'), 'none');
perform pg_temp.t('switch', 'select pg_temp.tap(3, ''waitlist_offer'', ''switch'')', 'no buttons: You have a seat in "ZZ One" (%You gave up your seat in "ZZ Two"%');
perform pg_temp.t('...seated in One', format(seat, 1, 3), 'confirmed');
perform pg_temp.t('...not in Two', format(seat, 2, 3), 'cancelled');
perform pg_temp.act(3, format('select public.cancel_signup(id) from public.signups where session_id = %L and player_id = %L', s||1, u||3));
perform pg_temp.deliver();
perform pg_temp.t('4 is next, with a seat in Two', 'select pg_temp.tap(4, ''waitlist_offer'', ''switch'')', 'Switch/Keep my other seat: %');
perform pg_temp.t('...switch without having been asked only asks', format(seat, 2, 4), 'confirmed');
perform pg_temp.t('keep', 'select pg_temp.tap(4, ''waitlist_offer'', ''keep'')', 'no buttons: You kept your seat in "ZZ Two" and left the waitlist for "ZZ One" (%');
perform pg_temp.t('...still in Two', format(seat, 2, 4), 'confirmed');
perform pg_temp.t('...off the waitlist', format(seat, 1, 4), 'cancelled');
perform pg_temp.deliver();
perform pg_temp.t('5 is next', 'select outcome from public.waitlist_offers where message_id = pg_temp.msg(5, ''waitlist_offer'')', 'open');

-- ---- 5. refused, but still possible later ---------------------------------------
update public.characters set dm_blocked = true where id = (h||5)::uuid;
perform pg_temp.t('blocked character: told, and the buttons stay', 'select pg_temp.tap(5, ''waitlist_offer'', ''take'')', 'Take the seat/No thanks: A seat has opened%A DM blocked your character%');
update public.characters set dm_blocked = false where id = (h||5)::uuid;

-- ---- 6. too late ----------------------------------------------------------------
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values ((s||1)::uuid, (u||6)::uuid, (h||6)::uuid, 'waitlist', 9);
update public.waitlist_offers set expires_at = now() where outcome = 'open' and session_id = (s||1)::uuid;
perform pg_temp.t('time ran out: the buttons must go', format(rem, 5, 'waitlist_offer'), 'A seat has opened in "ZZ One"%');
perform pg_temp.t('a late tap is told', 'select pg_temp.tap(5, ''waitlist_offer'', ''take'')', 'no buttons: %ran out, and it has gone to another player.**');
perform pg_temp.t('...the edit from before the tap is outdated', 'select public.finish_button_removal(pg_temp.msg(5, ''waitlist_offer''), 1::smallint, ''sent'')::text', 'false');
perform pg_temp.t('...5 keeps waiting', format(seat, 1, 5), 'waitlist');
perform private.advance_waitlist((s||1)::uuid);
perform pg_temp.deliver();
perform pg_temp.t('6 says no thanks', 'select pg_temp.tap(6, ''waitlist_offer'', ''no'')', 'no buttons: You''ve left the waitlist for "ZZ One" (%');
perform pg_temp.t('...off the waitlist at once', format(seat, 1, 6), 'cancelled');
perform pg_temp.t('...declined', 'select outcome from public.waitlist_offers where message_id = pg_temp.msg(6, ''waitlist_offer'')', 'declined');

-- ---- 7. answered on the site -----------------------------------------------------
update public.waitlist_offers set outcome = 'closed', closed_at = now() where outcome = 'open' and session_id = (s||1)::uuid;
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values ((s||1)::uuid, (u||6)::uuid, (h||6)::uuid, 'waitlist', 0);
delete from private.waitlist_released where session_id = (s||1)::uuid;
perform private.advance_waitlist((s||1)::uuid);
perform pg_temp.deliver();
perform pg_temp.act(6, format('select public.claim_seat(%L, %L)', s||1, h||6));
perform pg_temp.t('taken on the site: the buttons must go', format(rem, 6, 'waitlist_offer'), 'A seat has opened in "ZZ One"%');
perform pg_temp.t('...a tap still says how it stands', 'select pg_temp.tap(6, ''waitlist_offer'', ''no'')', 'no buttons: You have a seat in "ZZ One" (%');

-- ---- 8. the last hour ------------------------------------------------------------
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank)
  select (s||3)::uuid, (u||g)::uuid, (h||g)::uuid, 'waitlist', g from generate_series(1,3) g;
delete from private.waitlist_announcements where session_id = (s||3)::uuid;
perform private.advance_waitlist((s||3)::uuid);
perform pg_temp.deliver();
perform pg_temp.t('everyone gets the open seat with buttons', 'select count(*)::text from private.message_buttons b join public.signups g on g.id = b.signup_id where b.kind = ''open_seat'' and g.session_id = '''||s||'3''', '3');
perform pg_temp.t('while it''s open, they stay', format(rem, 1, 'waitlist_open_seat'), 'none');
perform pg_temp.t('1 is first', 'select pg_temp.tap(1, ''waitlist_open_seat'', ''take'')', 'no buttons: You have a seat in "ZZ Three" (%');
perform pg_temp.t('2 is too late', 'select pg_temp.tap(2, ''waitlist_open_seat'', ''take'')', 'no buttons: %Someone took the last seat.**');
perform pg_temp.t('...and keeps waiting', format(seat, 3, 2), 'waitlist');
perform pg_temp.t('3''s buttons must go', format(rem, 3, 'waitlist_open_seat'), 'There''s an open seat in "ZZ Three"%');

-- ---- 9. leave --------------------------------------------------------------------
insert into public.signups(session_id, player_id, character_id, status, confirmed_at) values
  ((s||4)::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now() - interval '2 hours'),
  ((s||4)::uuid, (u||2)::uuid, (h||2)::uuid, 'confirmed', now() - interval '1 hour');
perform pg_temp.act(7, format('select public.lower_seat_cap(%L, 1, (select array_agg(signup_id) from private.seats_over_cap(%L, 1)))', s||4, s||4));
perform pg_temp.deliver();
perform pg_temp.t('moved to the waitlist: it can be left', 'select (private.button_components(message_id, kind) #>> ''{0,components,0,label}'') from private.message_buttons where message_id = pg_temp.msg(2, ''seat_moved'')', 'Leave the waitlist');
perform pg_temp.t('...while waiting, the button stays', format(rem, 2, 'seat_moved'), 'none');
update public.sessions set seat_cap = 2 where id = (s||4)::uuid;  -- 2 gets an offer
update public.sessions set seat_cap = 1 where id = (s||4)::uuid;  -- and loses it
perform pg_temp.deliver();
perform pg_temp.t('held seat withdrawn: it can be left', 'select kind from private.message_buttons where message_id = pg_temp.msg(2, ''waitlist_withdrawn'')', 'leave');
perform pg_temp.t('...leaving', 'select pg_temp.tap(2, ''waitlist_withdrawn'', ''leave'')', 'no buttons: You''ve left the waitlist for "ZZ Four" (%');
perform pg_temp.t('...left', format(seat, 4, 2), 'cancelled');
perform pg_temp.t('...the older message''s button must go too', format(rem, 2, 'seat_moved'), 'The number of seats%');
perform pg_temp.t('Discord refuses for good: no more tries', 'select public.finish_button_removal(pg_temp.msg(2, ''seat_moved''), 1::smallint, ''failed'', ''discord_10008'')::text', 'true');
perform pg_temp.t('...recorded', 'select attempts::text from private.message_buttons where message_id = pg_temp.msg(2, ''seat_moved'')', '8');
perform pg_temp.t('...a deleted message isn''t a problem', 'select count(*)::text from private.find_problems() where key = ''buttons_failing''', '0');
update private.message_buttons set last_error = 'discord_http_500' where message_id = pg_temp.msg(2, 'seat_moved');
perform pg_temp.t('...anything else is reported', 'select count(*)::text from private.find_problems() where key = ''buttons_failing''', '1');

-- ---- 10. permissions ---------------------------------------------------------------
perform pg_temp.t('players and visitors can''t call any of it', $q$select count(*)::text from pg_proc p, unnest(array['anon', 'authenticated']) x
  where p.proname in ('answer_waitlist_message', 'claim_button_removals', 'finish_button_removal', 'claim_discord_messages', 'finish_discord_message', 'with_buttons', 'button_components', 'buttons_work', 'buttons_to_remove', 'buttons_to_send', 'body_above_buttons', 'below_buttons', 'spaced_body')
    and has_function_privilege(x, p.oid, 'execute')$q$, '0');
perform pg_temp.t('the sender can', $q$select count(*)::text from pg_proc p
  where p.proname in ('answer_waitlist_message', 'claim_button_removals', 'finish_button_removal', 'claim_discord_messages', 'finish_discord_message')
    and has_function_privilege('service_role', p.oid, 'execute')$q$, '5');
perform pg_temp.t('nobody reads the table', $q$select (has_table_privilege('anon', 'private.message_buttons', 'select') or has_table_privilege('authenticated', 'private.message_buttons', 'select'))::text$q$, 'false');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

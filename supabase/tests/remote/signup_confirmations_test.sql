-- Signup confirmations (migration 20261231235900_signup_confirmations): test for a
-- hosted Supabase project (dev only). Everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- Cast: 1..6 players with one character each. Sessions 1 and 2 are at the same
-- time and have 1 and 4 seats; 3 is a week later with 1 seat.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000d8';   -- + 1..6: accounts
  c text := 'd3000000-0000-4000-8000-0000000000d';   -- + 1..6: characters
  s text := 'd4000000-0000-4000-8000-0000000000d';   -- + 1..3: sessions
  a uuid := 'd2000000-0000-4000-8000-0000000000d1';
  ve uuid := 'd0000000-0000-4000-8000-0000000000d1';
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  -- As a player; 0 = as the database.
  execute $cf$create function pg_temp.t(p_name text, p_who int, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who > 0 then
    perform set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-4000-8000-000000000d8' || p_who, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
  end if;
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;
  -- A player's unsent confirmations: kind and text.
  execute $cf$create function pg_temp.msgs(p int) returns text language sql as $f$
    select coalesce(string_agg(kind || ': ' || body, '|' order by kind), 'none') from public.discord_messages
    where profile_id = ('00000000-0000-4000-8000-000000000d8' || p)::uuid and state = 'pending'
      and kind in ('signup_confirmed', 'signup_waiting') $f$$cf$;

-- ---- fixtures ------------------------------------------------------------------
delete from private.settings where key = 'discord_buttons';
insert into private.settings (key, value) values ('discord_buttons', 'on');
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-sc'||g||'@example.invalid', jsonb_build_object('full_name','zz_sc_'||g,'provider_id','988'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set waitlist_auto_seat = false where id::text like u||'_';
insert into public.venues(id, name, timezone) values (ve, 'ZZ SC Hall', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) select ('d1000000-0000-4000-8000-0000000000d'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,2) g;
insert into public.campaigns(id, name, type_id) select a, 'ZZ SC', id from public.campaign_types where key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id) select (c||g)::uuid, (u||g)::uuid, 'SC'||g, a from generate_series(1,6) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||g)::uuid, a, 'ZZ C'||g, ve, ('d1000000-0000-4000-8000-0000000000d'||(case g when 2 then 2 else 1 end))::uuid,
    timestamptz '2031-09-06 17:00 America/Chicago' + interval '7 days' * (g / 3), timestamptz '2031-09-06 21:00 America/Chicago' + interval '7 days' * (g / 3),
    case g when 2 then 4 else 1 end, 'published', now() - interval '2 days', now() - interval '1 day'
  from generate_series(1,3) g;

-- ---- 1. signing up ----------------------------------------------------------------
perform pg_temp.t('on by default', 1, 'select notify_signups::text from public.profiles where id = auth.uid()', 'true');
perform pg_temp.t('1 signs up', 1, format('select status::text from public.claim_seat(%L, %L)', s||1, c||1), 'confirmed');
perform pg_temp.t('...and is told', 0, 'select pg_temp.msgs(1)', 'signup_confirmed: You have a seat in "ZZ C1" (Sat, Sep 6, 5:00 PM) as SC1.%See or cancel your signup%turn these messages off%');
perform pg_temp.t('no buttons', 0, format('select coalesce(private.buttons_to_send(message_id)::text, ''none'') from private.signup_confirmations n join public.signups g on g.id = n.signup_id where g.player_id = %L', u||1), 'none');
perform pg_temp.t('sent right away, until the game', 0, format('select (next_attempt_at <= now())::text || ''/'' || (expires_at = ''2031-09-06 17:00 America/Chicago'')::text from public.discord_messages where profile_id = %L and kind = ''signup_confirmed''', u||1), 'true/true');

-- ---- 2. waitlist -------------------------------------------------------------------
perform pg_temp.t('2 waits', 2, format('select status::text from public.join_waitlist(%L, %L)', s||1, c||2), 'waitlist');
perform pg_temp.t('3 waits', 3, format('select status::text from public.join_waitlist(%L, %L)', s||1, c||3), 'waitlist');
perform pg_temp.t('2 is number 1', 0, 'select pg_temp.msgs(2)', 'signup_waiting: You''re number 1 on the waitlist for "ZZ C1" (%) as SC2.%See the session%');
perform pg_temp.t('3 is number 2', 0, 'select pg_temp.msgs(3)', 'signup_waiting: You''re number 2 on the waitlist%');
perform pg_temp.t('with the button', 0, format('select private.buttons_to_send(message_id) #>> ''{0,components,0,label}'' from private.signup_confirmations n join public.signups g on g.id = n.signup_id where g.player_id = %L', u||3), 'Leave the waitlist');
perform pg_temp.t('a tap on it works', 0, format('select public.answer_waitlist_message(message_id, ''9883'', ''leave'')->>''content'' from private.signup_confirmations n join public.signups g on g.id = n.signup_id where g.player_id = %L', u||3), '%left the waitlist%');
perform pg_temp.t('...3 is off the list', 3, 'select status::text from public.signups where player_id = auth.uid()', 'cancelled');
perform pg_temp.t('...and an unsent confirmation is dropped', 0, 'select pg_temp.msgs(3)', 'none');

-- ---- 3. switching --------------------------------------------------------------------
perform pg_temp.t('1 switches to C2', 1, format('select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = ''confirmed''), %L, %L)', s||2, c||1), 'confirmed');
perform pg_temp.t('one message, with both games', 0, 'select pg_temp.msgs(1)', 'signup_confirmed: You have a seat in "ZZ C2" (%) as SC1.%You gave up your seat in "ZZ C1".%');
perform pg_temp.t('...and only one', 0, 'select (pg_temp.msgs(1) like ''%|%'')::text', 'false');
perform pg_temp.t('a refused switch sends nothing', 1, format('select status::text from public.switch_seat((select id from public.signups where player_id = auth.uid() and status = ''confirmed''), %L, %L)', s||3, c||1), 'ERR: NOT_OVERLAPPING%');
perform pg_temp.t('...the message still stands', 0, 'select pg_temp.msgs(1)', 'signup_confirmed: %"ZZ C2"%');

-- ---- 4. cancelling before it's sent, signing up again -----------------------------------
perform pg_temp.t('1 cancels', 1, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and status = ''confirmed''))', 'cancelled');
perform pg_temp.t('...dropped', 0, 'select pg_temp.msgs(1)', 'none');
perform pg_temp.t('1 signs up again', 1, format('select status::text from public.claim_seat(%L, %L)', s||2, c||1), 'confirmed');
perform pg_temp.t('...told again, without the old switch', 0, 'select (pg_temp.msgs(1) like ''signup_confirmed: %"ZZ C2"%'' and pg_temp.msgs(1) not like ''%gave up%'')::text', 'true');
perform pg_temp.t('one already sent is left alone', 0, format('with x as (update public.discord_messages set state = ''sent'', sent_at = now() where profile_id = %L and state = ''pending'' returning 1) select count(*)::text from x', u||1), '1');
perform pg_temp.t('1 cancels again', 1, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and status = ''confirmed''))', 'cancelled');
perform pg_temp.t('...still sent', 0, format('select count(*)::text from public.discord_messages where profile_id = %L and state = ''sent''', u||1), '1');

-- ---- 5. automatic seating: its own message, no second one ---------------------------------
perform pg_temp.t('4 takes C3', 4, format('select status::text from public.claim_seat(%L, %L)', s||3, c||4), 'confirmed');
update public.profiles set waitlist_auto_seat = true, waitlist_overnight = true where id = (u||5)::uuid;
perform pg_temp.t('5 waits for C3', 5, format('select status::text from public.join_waitlist(%L, %L)', s||3, c||5), 'waitlist');
perform pg_temp.t('4 cancels', 4, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and status = ''confirmed''))', 'cancelled');
perform pg_temp.t('5 is seated', 5, 'select status::text from public.signups where player_id = auth.uid()', 'confirmed');
perform pg_temp.t('...with one message, the old kind', 0, format('select string_agg(kind, '','') from public.discord_messages where profile_id = %L and state = ''pending''', u||5), 'waitlist_seated');

-- ---- 6. the switch --------------------------------------------------------------------------
perform pg_temp.t('6 signs up', 6, format('select status::text from public.claim_seat(%L, %L)', s||2, c||6), 'confirmed');
perform pg_temp.t('6 turns it off', 6, 'update public.profiles set notify_signups = false where id = auth.uid() returning notify_signups::text', 'false');
perform pg_temp.t('...the waiting one is dropped', 0, 'select pg_temp.msgs(6)', 'none');
perform pg_temp.t('6 cancels', 6, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and status = ''confirmed''))', 'cancelled');
perform pg_temp.t('6 signs up', 6, format('select status::text from public.claim_seat(%L, %L)', s||2, c||6), 'confirmed');
perform pg_temp.t('...no message', 0, 'select pg_temp.msgs(6)', 'none');
perform pg_temp.t('not for someone else', 6, format('update public.profiles set notify_signups = false where id = %L returning notify_signups::text', u||1), '<null>');
perform pg_temp.t('seat messages off doesn''t turn these off', 2, 'update public.profiles set notify_seats = false where id = auth.uid() returning notify_signups::text', 'true');
perform pg_temp.t('...the waiting one stays', 0, 'select pg_temp.msgs(2)', 'signup_waiting: %');

-- ---- 7. permissions ---------------------------------------------------------------------------
perform pg_temp.t('nobody calls the parts', 0, $q$select count(*)::text from pg_proc p, unnest(array['anon','authenticated']) x
  where p.proname in ('confirm_signup','drop_signup_confirmation','signup_confirmation_body','signup_changed') and has_function_privilege(x, p.oid, 'execute')$q$, '0');
perform pg_temp.t('or reads the table', 6, 'select count(*)::text from private.signup_confirmations', 'ERR: permission denied%');
perform pg_temp.t('visitors still can''t sign up', 0, $q$select count(*)::text from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('claim_seat','join_waitlist','switch_seat') and has_function_privilege('anon', p.oid, 'execute')$q$, '0');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

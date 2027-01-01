-- Reminders on game day (migration 20270101200000_game_reminders): test for a
-- hosted Supabase project (dev only). Everything rolls back, and the "error"
-- starts with TEST_RESULTS. Every entry should have "ok": true.
-- The venue is in a made-up place where it's between 9 and 10 AM right now.
-- Sessions: 1 today 5 PM (2 seats), 2 tomorrow, 3 today 6 PM, 4 a draft today.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000e7';   -- + 1..6: accounts
  c text := 'e3000000-0000-4000-8000-0000000000e';   -- + 1..6: characters
  s text := 'e4000000-0000-4000-8000-0000000000e';   -- + 1..4: sessions
  a uuid := 'e2000000-0000-4000-8000-0000000000e1';
  ve uuid := 'e0000000-0000-4000-8000-0000000000e1';
  h int := extract(hour from now() at time zone 'UTC');
  tz text;
  today date;
  nine timestamptz;
begin
  -- "Etc/GMT+5" is 5 hours BEHIND UTC; it goes from -14 to +12.
  tz := 'Etc/GMT' || case when h - 9 > 12 then to_char(h - 9 - 24, 'FMS90') else to_char(h - 9, 'FMS90') end;
  today := (now() at time zone tz)::date;
  nine := (today + time '09:00') at time zone tz;
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  -- As a player; 0 = as the database.
  execute $cf$create function pg_temp.t(p_name text, p_who int, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who > 0 then
    perform set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-4000-8000-000000000e7' || p_who, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
  end if;
  begin execute p_sql into g; g := coalesce(g, '<null>');
  exception when others then g := 'ERR: ' || sqlerrm; end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  insert into r(name, expect, got, ok) values (p_name, p_expect, g, g like p_expect);
end $f$$cf$;
  -- A player's reminders, newest last: state and text.
  execute $cf$create function pg_temp.msgs(p int) returns text language sql as $f$
    select coalesce(string_agg(m.state || ': ' || m.body, '|' order by (m.state = 'pending'), m.id), 'none') from public.discord_messages m
    where m.profile_id = ('00000000-0000-4000-8000-000000000e7' || p)::uuid and m.kind = 'game_reminder' $f$$cf$;
  -- Taps a button on a player's latest reminder; p_as = who taps.
  execute $cf$create function pg_temp.tap(p int, p_action text, p_as int default null) returns text language sql as $f$
    select coalesce((select string_agg(x->>'label', ', ') from jsonb_path_query(a.j, '$.components[*].components[*]') x), 'no buttons') || ': ' || (a.j->>'content')
    from (select public.answer_reminder_message(g.message_id, '987' || coalesce(p_as, p), p_action) as j
          from private.game_reminders g join public.signups su on su.id = g.signup_id
          where su.player_id = ('00000000-0000-4000-8000-000000000e7' || p)::uuid
          order by g.starts_at limit 1) a $f$$cf$;
  execute $cf$create function pg_temp.run() returns text language sql as $f$ select private.send_game_reminders()::text $f$$cf$;

-- ---- fixtures ------------------------------------------------------------------
delete from private.settings where key = 'discord_buttons';
insert into private.settings (key, value) values ('discord_buttons', 'on');
insert into private.settings (key, value) values ('site_url', 'https://x.invalid') on conflict (key) do update set value = excluded.value;
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-gr'||g||'@example.invalid', jsonb_build_object('full_name','zz_gr_'||g,'provider_id','987'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set waitlist_auto_seat = false where id::text like u||'_';
insert into public.venues(id, name, timezone) values (ve, 'ZZ GR Hall', tz);
insert into public.game_tables(id, venue_id, name) select ('e1000000-0000-4000-8000-0000000000e'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,4) g;
insert into public.campaigns(id, name, type_id) select a, 'ZZ GR', id from public.campaign_types where key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id) select (c||g)::uuid, (u||g)::uuid, 'GR'||g, a from generate_series(1,6) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||g)::uuid, a, 'ZZ G'||g, ve, ('e1000000-0000-4000-8000-0000000000e'||g)::uuid, x.st, x.st + interval '3 hours',
    case g when 1 then 2 else 4 end, (case g when 4 then 'draft' else 'published' end)::public.session_status, now() - interval '3 days', now() - interval '2 days'
  from generate_series(1,4) g,
  lateral (select nine + case g when 1 then interval '8 hours' when 2 then interval '32 hours' when 3 then interval '9 hours' else interval '8 hours' end as st) x;
-- 1, 2: seats in game 1 since yesterday; 3: on its waitlist; 4: a seat in game 2;
-- 5: a seat in game 3, taken after 9 AM; 6: a seat in the draft.
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank) values
  ((s||1)::uuid, (u||1)::uuid, (c||1)::uuid, 'confirmed', now() - interval '1 day', null),
  ((s||1)::uuid, (u||2)::uuid, (c||2)::uuid, 'confirmed', now() - interval '1 day', null),
  ((s||1)::uuid, (u||3)::uuid, (c||3)::uuid, 'waitlist', null, 1),
  ((s||2)::uuid, (u||4)::uuid, (c||4)::uuid, 'confirmed', now() - interval '1 day', null),
  ((s||3)::uuid, (u||5)::uuid, (c||5)::uuid, 'confirmed', nine + interval '1 second', null),
  ((s||4)::uuid, (u||6)::uuid, (c||6)::uuid, 'confirmed', now() - interval '1 day', null);

-- ---- 1. the moment ------------------------------------------------------------------
perform pg_temp.t(x.start || ' -> ' || x.due, 0, format('select to_char(private.game_reminder_time(timestamp %L at time zone ''America/Chicago'', ''America/Chicago'') at time zone ''America/Chicago'', ''YYYY-MM-DD HH24:MI'')', x.start), x.due)
from (values ('2031-09-06 17:00', '2031-09-06 09:00'), ('2031-09-06 11:00', '2031-09-06 09:00'), ('2031-09-06 10:30', '2031-09-06 08:30'),
             ('2031-09-06 08:00', '2031-09-06 06:00'), ('2031-09-06 23:30', '2031-09-06 09:00'), ('2031-11-02 17:00', '2031-11-02 09:00')) x(start, due);

-- ---- 2. who gets one -----------------------------------------------------------------
perform pg_temp.run();
perform pg_temp.t('1 is reminded', 0, 'select pg_temp.msgs(1)', 'pending: Reminder: you have a seat in "ZZ G1" (%, 5:00 PM) as GR1, at ZZ T1 in ZZ GR Hall.%Can''t make it? Give up your seat here, so someone else can play: <http%turn these messages off on your profile.');
perform pg_temp.t('so is 2', 0, 'select pg_temp.msgs(2)', 'pending: %as GR2%');
perform pg_temp.t('not the waitlist', 0, 'select pg_temp.msgs(3)', 'none');
perform pg_temp.t('not for tomorrow', 0, 'select pg_temp.msgs(4)', 'none');
perform pg_temp.t('not a seat taken after the moment', 0, 'select pg_temp.msgs(5)', 'none');
perform pg_temp.t('not for a draft', 0, 'select pg_temp.msgs(6)', 'none');
perform pg_temp.run();
perform pg_temp.t('only once', 0, 'select (pg_temp.msgs(1) like ''%|%'')::text', 'false');
perform pg_temp.t('sent right away, until the game', 0, format('select (next_attempt_at <= now())::text || ''/'' || (expires_at = %L)::text from public.discord_messages where profile_id = %L and kind = ''game_reminder''', nine + interval '8 hours', u||1), 'true/true');
perform pg_temp.t('as sent: text, button, last line', 0, format('select body || '' # '' || components::text from public.claim_discord_messages(50) where discord_id = ''9871'' and body like ''Reminder%%'''), '%Or just tap below: # %I can''t make it%turn these messages off%');
update public.discord_messages set state = 'sent', sent_at = now() where kind = 'game_reminder' and state in ('pending', 'sending') and profile_id::text like u||'_';
update private.message_buttons set discord_message_id = 'x' || signup_id, channel_id = 'y' where kind = 'reminder';

-- ---- 3. taps ---------------------------------------------------------------------------
perform pg_temp.t('somebody else''s tap', 0, 'select pg_temp.tap(1, ''giveup'', 2)', 'no buttons: These buttons don''t work any more.');
perform pg_temp.t('can''t make it: asks', 0, 'select pg_temp.tap(1, ''cant'')', 'Yes, give up my seat, No, keep my seat: Reminder%**Are you sure?**%');
perform pg_temp.t('...nothing happened yet', 1, 'select status::text from public.signups where player_id = auth.uid()', 'confirmed');
perform pg_temp.t('no: the message is back', 0, 'select pg_temp.tap(1, ''keepseat'')', 'I can''t make it: Reminder%Or just tap below:');
perform pg_temp.t('...still seated', 1, 'select status::text from public.signups where player_id = auth.uid()', 'confirmed');
perform pg_temp.t('yes: given up', 0, 'select pg_temp.tap(1, ''giveup'')', 'no buttons: You gave up your seat in "ZZ G1" (%If you change your mind, sign up%');
perform pg_temp.t('...really', 1, 'select status::text from public.signups where player_id = auth.uid()', 'cancelled');
perform pg_temp.t('...3 on the waitlist is offered it', 0, format('select count(*)::text from public.waitlist_offers o join public.signups g on g.id = o.signup_id where g.player_id = %L and o.outcome = ''open''', u||3), '1');
perform pg_temp.t('a second tap says the same', 0, 'select pg_temp.tap(1, ''cant'')', 'no buttons: You gave up your seat%');
perform pg_temp.t('an unknown action', 0, 'select pg_temp.tap(2, ''take'')', 'ERR: BAD_ACTION');
perform pg_temp.t('the waitlist''s function gives nothing away here', 0, 'select pg_temp.tap(2, null)', 'ERR: BAD_ACTION');

-- ---- 4. the game or the seat changes -------------------------------------------------------
perform pg_temp.t('2''s button stays', 0, format('select count(*)::text from private.buttons_to_remove() b join public.signups g on g.id = b.signup_id where g.player_id = %L', u||2), '0');
update public.sessions set starts_at = starts_at + interval '1 hour', ends_at = ends_at + interval '1 hour' where id = (s||1)::uuid;
perform pg_temp.t('moved: the button goes', 0, format('select count(*)::text from private.buttons_to_remove() b join public.signups g on g.id = b.signup_id where g.player_id = %L', u||2), '1');
perform pg_temp.run();
perform pg_temp.t('...reminded again, with the new time', 0, 'select pg_temp.msgs(2)', 'sent: %5:00 PM%|pending: %6:00 PM%');
perform pg_temp.t('...the new button works', 0, 'select pg_temp.tap(2, ''cant'')', 'Yes, give up my seat%6:00 PM%');
update public.sessions set starts_at = starts_at + interval '1 day', ends_at = ends_at + interval '1 day' where id = (s||1)::uuid;
perform pg_temp.run();
perform pg_temp.t('moved to tomorrow: the unsent one is dropped', 0, 'select pg_temp.msgs(2)', '%expired: %6:00 PM%');
perform pg_temp.t('...no new one yet', 0, 'select (pg_temp.msgs(2) like ''%pending%'')::text', 'false');
perform pg_temp.t('...a late tap says so, and keeps the seat', 0, 'select pg_temp.tap(2, ''giveup'')', 'no buttons: This game has moved. It''s now "ZZ G1" (%');
perform pg_temp.t('...seated', 2, 'select status::text from public.signups where player_id = auth.uid()', 'confirmed');

-- ---- 5. given up before it's sent, and the switch -------------------------------------------
update public.signups set confirmed_at = now() - interval '1 day' where player_id = (u||5)::uuid;
perform pg_temp.run();
perform pg_temp.t('5 is due one', 0, 'select pg_temp.msgs(5)', 'pending: %');
perform pg_temp.t('...turns reminders off', 5, 'update public.profiles set notify_games = false where id = auth.uid() returning notify_games::text', 'false');
perform pg_temp.t('...dropped', 0, 'select pg_temp.msgs(5)', 'expired: %');
delete from private.game_reminders;
perform pg_temp.run();
perform pg_temp.t('...and no new one', 0, 'select pg_temp.msgs(5)', 'expired: %');
update public.profiles set notify_games = true, notify_seats = false, notify_signups = false where id = (u||5)::uuid;
perform pg_temp.run();
perform pg_temp.t('the other switches don''t matter', 0, 'select (pg_temp.msgs(5) like ''%pending: %'')::text', 'true');
perform pg_temp.t('...cancels on the site', 5, 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid()))', 'cancelled');
perform pg_temp.run();
perform pg_temp.t('...the unsent one is dropped', 0, 'select (pg_temp.msgs(5) like ''%pending%'')::text', 'false');
perform pg_temp.t('not someone else''s switch', 5, format('update public.profiles set notify_games = false where id = %L returning notify_games::text', u||1), '<null>');

-- ---- 6. permissions ---------------------------------------------------------------------------
perform pg_temp.t('players and visitors can''t call any of it', 0, $q$select count(*)::text from pg_proc p, unnest(array['anon','authenticated']) x
  where p.proname in ('game_reminder_time','game_reminder_body','send_game_reminders','answer_reminder_message') and has_function_privilege(x, p.oid, 'execute')$q$, '0');
perform pg_temp.t('the tap receiver can', 0, $q$select has_function_privilege('service_role', 'public.answer_reminder_message(uuid,text,text)', 'execute')::text$q$, 'true');
perform pg_temp.t('nobody reads the table', 5, 'select count(*)::text from private.game_reminders', 'ERR: permission denied%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

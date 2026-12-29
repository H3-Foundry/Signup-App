-- Messages about cancelled and moved games, and the overlap check: test for a
-- hosted Supabase project (dev only). Same shape as hand_over_test.sql: everything
-- rolls back, and the "error" starts with TEST_RESULTS. Every entry should have
-- "ok": true. Needs migration 20261230030000_schedule_messages.
-- Cast: 1 and 2 have a seat in a, 3 waits; 1 also has one in b; 4 isn't in either;
-- 5 runs the campaign, 6 is a DM elsewhere. a: Sunday 2031-09-07, 5 to 9 PM.
-- b: the Monday after, same times. c: tomorrow, 1 has a seat.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000e9';   -- + 1..6: accounts
  h text := 'e3000000-0000-4000-8000-0000000000c';   -- + 1..4: characters
  k uuid := 'e2000000-0000-4000-8000-0000000000c1';
  s text := 'e4000000-0000-4000-8000-0000000000c';   -- + a, b, c: sessions
  ve uuid := 'e0000000-0000-4000-8000-0000000000c1';
  msgs text; body text; sent text; clash text; wall text;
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
  select (u||g)::uuid, 'zz-sc'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_sc_'||g,'provider_id','979'||g,'custom_claims',jsonb_build_object('global_name','ZZ Sc '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,6) g;
update public.profiles set role = 'dm' where id in ((u||5)::uuid, (u||6)::uuid);
update public.profiles set notify_seats = false where id = (u||2)::uuid;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Sc Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select ('e1000000-0000-4000-8000-0000000000c'||g)::uuid, ve, 'ZZ T'||g from generate_series(1,3) g;
insert into public.campaigns(id, name, type_id) select k, 'ZZ Sc', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (k, (u||5)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'SC'||g, k from generate_series(1,4) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
  ((s||'a')::uuid, k, 'ZZ *A*', ve, 'e1000000-0000-4000-8000-0000000000c1', '2031-09-07 17:00 America/Chicago', '2031-09-07 21:00 America/Chicago', 2, 'published', '2025-01-01', '2025-01-01'),
  ((s||'b')::uuid, k, 'ZZ B',   ve, 'e1000000-0000-4000-8000-0000000000c2', '2031-09-08 17:00 America/Chicago', '2031-09-08 21:00 America/Chicago', 4, 'published', '2025-01-01', '2025-01-01'),
  ((s||'c')::uuid, k, 'ZZ C',   ve, 'e1000000-0000-4000-8000-0000000000c3', now() + interval '20 hours', now() + interval '23 hours', 4, 'published', '2025-01-01', '2025-01-01');
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank) values
  ((s||'a')::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||'a')::uuid, (u||2)::uuid, (h||2)::uuid, 'confirmed', now(), null),
  ((s||'a')::uuid, (u||3)::uuid, (h||3)::uuid, 'waitlist', null, 1),
  ((s||'b')::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||'c')::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null);

-- Waiting messages: player:kind
msgs := 'select coalesce(string_agg(right(profile_id::text,1)||'':''||replace(kind,''session_'',''''), '' '' order by profile_id, kind), ''none'') from public.discord_messages where kind like ''session%'' and state = ''pending'' and profile_id::text like '''||u||'_''';
body := 'select body from public.discord_messages where kind like ''session%%'' and state = ''pending'' and profile_id = '''||u||'%s''';
sent := 'update public.discord_messages set state = ''sent'', sent_at = now(), attempts = 1 where state = ''pending'' and profile_id::text like '''||u||'_''';
clash := 'select coalesce(string_agg(right(player_name,1)||'' ''||other_title, '', ''), ''none'') from public.preview_session_clashes('''||s||'%s'', ''%s America/Chicago'', ''%s America/Chicago'')';

-- ---- the DM's warning
perform pg_temp.t('no overlap today', u||5, format(clash, 'a', '2031-09-07 17:00', '2031-09-07 21:00'), 'none');
perform pg_temp.t('Monday: 1 is in both', u||5, format(clash, 'a', '2031-09-08 18:00', '2031-09-08 22:00'), '1 ZZ B');
perform pg_temp.t('back to back is fine', u||5, format(clash, 'a', '2031-09-08 21:00', '2031-09-08 23:00'), 'none');
perform pg_temp.t('b only shares 1 with a', u||5, format(clash, 'b', '2031-09-07 20:00', '2031-09-07 23:00'), '1 ZZ *A*');
perform pg_temp.t('end before start: nothing', u||5, format(clash, 'a', '2031-09-08 22:00', '2031-09-08 18:00'), 'none');
perform pg_temp.t('another DM can''t ask', u||6, format(clash, 'a', '2031-09-08 18:00', '2031-09-08 22:00'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('nor a player', u||1, format(clash, 'a', '2031-09-08 18:00', '2031-09-08 22:00'), 'ERR: NOT_ALLOWED');
perform pg_temp.t('nor a visitor', 'anon', format(clash, 'a', '2031-09-08 18:00', '2031-09-08 22:00'), 'ERR: permission denied%');

-- ---- moved
update public.sessions set description = 'x', seat_cap = 3 where id = (s||'b')::uuid;
perform pg_temp.t('other changes: no message', 'postgres', msgs, 'none');
update public.sessions set starts_at = '2031-09-07 18:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('everyone with a place, also with seat messages off', 'postgres', msgs, '1:moved 2:moved 3:moved');
perform pg_temp.t('what 1 reads', 'postgres', format(body, 1), '"ZZ \\*A\\*" has been rescheduled.'||E'\n'||'**Old time:** Sun, Sep 7, 5:00 PM to 9:00 PM'||E'\n'||'**New time:** Sun, Sep 7, 6:00 PM to 9:00 PM'||E'\n'||'You still have your seat. If this time doesn''t work for you, please give up your seat so someone else can play.'||E'\n'||'See or cancel your signup%');
perform pg_temp.t('what 3 reads', 'postgres', format(body, 3), '%You''re still on the waitlist. If this time doesn''t work for you, you can leave the waitlist.%');
update public.sessions set starts_at = '2031-09-07 16:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('moved again before it went out: still one each', 'postgres', msgs, '1:moved 2:moved 3:moved');
perform pg_temp.t('...from the time they know', 'postgres', format(body, 2), '%Old time:** Sun, Sep 7, 5:00 PM%New time:** Sun, Sep 7, 4:00 PM%');
update public.sessions set starts_at = '2031-09-07 17:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('moved back: nothing to say', 'postgres', msgs, 'none');

-- ---- another table or venue
insert into public.venues(id, name, address, timezone) values ('e0000000-0000-4000-8000-0000000000c2', 'ZZ Sc Library', '1 Main St', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('e1000000-0000-4000-8000-0000000000c9', 'e0000000-0000-4000-8000-0000000000c2', 'ZZ L1'), ('e1000000-0000-4000-8000-0000000000c8', ve, 'ZZ T8');
update public.sessions set table_id = 'e1000000-0000-4000-8000-0000000000c8' where id = (s||'a')::uuid;
perform pg_temp.t('another table: no message', 'postgres', msgs, 'none');
update public.sessions set venue_id = 'e0000000-0000-4000-8000-0000000000c2', table_id = 'e1000000-0000-4000-8000-0000000000c9' where id = (s||'a')::uuid;
perform pg_temp.t('another venue: everyone', 'postgres', msgs, '1:moved 2:moved 3:moved');
perform pg_temp.t('what 1 reads about it', 'postgres', format(body, 1), '"ZZ \\*A\\*" has moved to another venue.'||E'\n'||'**When:** Sun, Sep 7, 5:00 PM to 9:00 PM (no change)'||E'\n'||'**Old venue:** ZZ Sc Venue'||E'\n'||'**New venue:** ZZ Sc Library, 1 Main St'||E'\n'||'You still have your seat. If this venue doesn''t work for you, please give up your seat%');
update public.sessions set starts_at = '2031-09-07 16:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('and another time: one message with both', 'postgres', format(body, 2), '%has been rescheduled.%Old time:** Sun, Sep 7, 5:00 PM%New time:** Sun, Sep 7, 4:00 PM%Old venue:** ZZ Sc Venue%New venue:** ZZ Sc Library%');
update public.sessions set starts_at = '2031-09-07 17:00 America/Chicago', venue_id = ve, table_id = 'e1000000-0000-4000-8000-0000000000c1' where id = (s||'a')::uuid;
perform pg_temp.t('all put back: nothing to say', 'postgres', msgs, 'none');

-- ---- two games at once
update public.sessions set starts_at = '2031-09-08 18:00 America/Chicago', ends_at = '2031-09-08 22:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('1 is told to choose', 'postgres', format(body, 1), '%You still have your seat.%**You''re now signed up for two games at once.** Please review them and cancel one:%"ZZ \\*A\\*", Mon, Sep 8, 6:00 PM to 10:00 PM.%"ZZ B", Mon, Sep 8, 5:00 PM to 9:00 PM.%');
perform pg_temp.t('2 isn''t', 'postgres', 'select (body not like ''%at once%'')::text from public.discord_messages where state = ''pending'' and profile_id = '''||u||'2''', 'true');
perform pg_temp.t('nobody lost a seat', 'postgres', 'select count(*)::text from public.signups where status = ''confirmed'' and player_id::text like '''||u||'_''', '4');
perform pg_temp.t('no new overlap, no warning', u||5, format(clash, 'a', '2031-09-08 18:30', '2031-09-08 22:00'), 'none');
execute sent;

-- ---- giving up a place before the message goes out
update public.sessions set starts_at = '2031-09-08 18:15 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('from what they were told', 'postgres', format(body, 2), '%Old time:** Mon, Sep 8, 6:00 PM%');
perform pg_temp.t('3 leaves', u||3, 'select status::text from public.leave_waitlist((select id from public.signups where player_id = auth.uid() and status = ''waitlist''))', 'cancelled');
perform pg_temp.t('3''s message is dropped', 'postgres', msgs, '1:moved 2:moved');
perform pg_temp.t('3 waits again', u||3, 'select status::text from public.join_waitlist('''||s||'a'', '''||h||'3'')', 'waitlist');
execute sent;

-- ---- a lower seat cap saved together with a new time
update public.sessions set starts_at = '2031-09-08 18:30 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('5 lowers the cap to 1', u||5, 'select public.lower_seat_cap('''||s||'a'', 1, array(select signup_id from public.preview_lower_seat_cap('''||s||'a'', 1)))::text', '1');
perform pg_temp.t('whoever lost their seat isn''t told they have it', 'postgres', 'select string_agg((m.body like ''%You still have your seat%'')::text, '','') from public.discord_messages m join public.signups su on su.player_id = m.profile_id and su.session_id = '''||s||'a'' and su.status = ''waitlist'' and su.confirmed_at is not null where m.kind = ''session_moved'' and m.state = ''pending''', 'false');
perform pg_temp.t('...but still gets the new time', 'postgres', msgs, '1:moved 2:moved 3:moved');
update public.sessions set starts_at = '2031-09-08 18:15 America/Chicago', seat_cap = 2 where id = (s||'a')::uuid;
update public.signups set status = 'confirmed', waitlist_rank = null where session_id = (s||'a')::uuid and status = 'waitlist' and confirmed_at is not null;
execute sent;

-- ---- cancelled and back on
update public.sessions set status = 'cancelled' where id = (s||'a')::uuid;
perform pg_temp.t('all three', 'postgres', msgs, '1:cancelled 2:cancelled 3:cancelled');
perform pg_temp.t('what 2 reads', 'postgres', format(body, 2), '"ZZ \\*A\\*" on Mon, Sep 8, 6:15 PM to 10:00 PM has been cancelled.'||E'\n'||'You had a seat in this game. You don''t need to do anything.');
perform pg_temp.t('what 3 reads', 'postgres', format(body, 3), '%You were on the waitlist for this game.%');
update public.sessions set status = 'published' where id = (s||'a')::uuid;
perform pg_temp.t('undone before it went out: nothing', 'postgres', msgs, 'none');
update public.sessions set status = 'cancelled' where id = (s||'a')::uuid;
execute sent;
update public.sessions set starts_at = '2031-09-09 18:00 America/Chicago', ends_at = '2031-09-09 22:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('moving a cancelled game: nothing yet', 'postgres', msgs, 'none');
perform pg_temp.t('restoring it on Monday would overlap', u||5, format(clash, 'a', '2031-09-08 18:15', '2031-09-08 22:00'), '1 ZZ B');
update public.sessions set status = 'published' where id = (s||'a')::uuid;
perform pg_temp.t('back on', 'postgres', msgs, '1:restored 2:restored 3:restored');
perform pg_temp.t('what 2 reads then', 'postgres', format(body, 2), '%was cancelled, but it''s back on.'||E'\n'||'**When:** Tue, Sep 9, 6:00 PM to 10:00 PM%You still have your seat.%');
update public.sessions set status = 'cancelled' where id = (s||'a')::uuid;
perform pg_temp.t('cancelled again before that went out: nothing', 'postgres', msgs, 'none');

-- ---- one update that does both
update public.sessions set status = 'published' where id = (s||'a')::uuid;
execute sent;
update public.sessions set status = 'cancelled', starts_at = '2031-09-10 18:00 America/Chicago', ends_at = '2031-09-10 22:00 America/Chicago' where id = (s||'a')::uuid;
perform pg_temp.t('names the date they know', 'postgres', format(body, 2), '%on Tue, Sep 9, 6:00 PM%cancelled%');
execute sent;

-- ---- when: far away waits for the morning, within a day goes at once
wall := 'select case when next_attempt_at <= now() then ''now'' else to_char(next_attempt_at at time zone ''America/Chicago'', ''HH24:MI'') end from public.discord_messages where state = ''pending'' and kind like ''session%%'' and profile_id = '''||u||'%s''';
update public.waitlist_settings set quiet_from = '23:59:30', quiet_until = '23:59';   -- nearly always quiet
update public.sessions set starts_at = '2031-09-08 16:00 America/Chicago' where id = (s||'b')::uuid;
perform pg_temp.t('far away: not at night', 'postgres', format(wall, 1), '23:59');
execute sent;
update public.profiles set waitlist_overnight = true where id = (u||1)::uuid;
update public.sessions set starts_at = '2031-09-08 16:30 America/Chicago' where id = (s||'b')::uuid;
perform pg_temp.t('...unless they chose overnight messages', 'postgres', format(wall, 1), 'now');
execute sent;
update public.profiles set waitlist_overnight = false where id = (u||1)::uuid;
update public.sessions set starts_at = now() + interval '40 hours', ends_at = now() + interval '43 hours' where id = (s||'c')::uuid;
perform pg_temp.t('tomorrow''s game moved later: at once', 'postgres', format(wall, 1), 'now');
execute sent;
update public.sessions set starts_at = now() + interval '3 hours', ends_at = now() + interval '6 hours' where id = (s||'c')::uuid;
perform pg_temp.t('moved to today: at once', 'postgres', format(wall, 1), 'now');
execute sent;
update public.sessions set status = 'cancelled' where id = (s||'c')::uuid;
perform pg_temp.t('today''s game cancelled: at once', 'postgres', format(wall, 1), 'now');
execute sent;

-- ---- over
update public.sessions set status = 'published' where id = (s||'c')::uuid;
execute sent;
update public.sessions set starts_at = now() - interval '2 hours', ends_at = now() + interval '1 hour' where id = (s||'c')::uuid;
perform pg_temp.t('corrected to a time that has passed: nothing', 'postgres', msgs, 'none');
update public.sessions set status = 'cancelled' where id = (s||'c')::uuid;
perform pg_temp.t('cancelled after the start: nothing', 'postgres', msgs, 'none');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

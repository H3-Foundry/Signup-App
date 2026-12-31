-- The six fixes of migration 20261231050000_general_review_fixes: test for a
-- hosted Supabase project (dev only). Same shape as hand_over_test.sql: everything
-- rolls back, and the "error" starts with TEST_RESULTS. Every entry should have
-- "ok": true.
-- Cast: 1 to 4 play, 5 runs the campaign, 6's character is inactive, 7 is an
-- admin, 8 has a character in the other campaign only.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000f1';   -- + 1..8: accounts
  h text := 'f3000000-0000-4000-8000-0000000000c';   -- + 1..8: characters
  k uuid := 'f2000000-0000-4000-8000-0000000000c1';
  k2 uuid := 'f2000000-0000-4000-8000-0000000000c2';
  s text := 'f4000000-0000-4000-8000-0000000000c';   -- + a..f: sessions
  tb text := 'f1000000-0000-4000-8000-0000000000c';   -- + 1..6: tables, 6 in the second venue
  ve uuid := 'f0000000-0000-4000-8000-0000000000c1';
  ve2 uuid := 'f0000000-0000-4000-8000-0000000000c2';
  seats text; msgs text; body text; sent text;
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who <> 'postgres' then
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
  select (u||g)::uuid, 'zz-gr'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_gr_'||g,'provider_id','978'||g,'custom_claims',jsonb_build_object('global_name','ZZ Gr '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,8) g;
update public.profiles set role = 'dm' where id = (u||5)::uuid;
update public.profiles set role = 'admin' where id = (u||7)::uuid;
insert into public.venues(id, name, address, timezone) values
  (ve, 'ZZ Gr Hall', null, 'America/Chicago'), (ve2, 'ZZ Gr Library', '1 Main St', 'America/Chicago');
insert into public.game_tables(id, venue_id, name)
  select (tb||g)::uuid, case when g = 6 then ve2 else ve end, 'ZZ T'||g from generate_series(1,6) g;
insert into public.campaigns(id, name, type_id)
  select x.id, x.name, ty.id from (values (k, 'ZZ Gr'), (k2, 'ZZ Gr Other')) x(id, name), public.campaign_types ty where ty.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (k, (u||5)::uuid);
insert into public.characters(id, owner_id, name, campaign_id, active)
  select (h||g)::uuid, (u||g)::uuid, 'GR'||g, case when g = 8 then k2 else k end, g <> 6 from generate_series(1,8) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.i)::uuid, k, 'ZZ '||upper(x.i), ve, (tb||x.tno)::uuid, x.d, x.d + interval '3 hours', x.cap, 'published', '2025-01-01', '2025-01-01'
  from (values ('a', 1, timestamptz '2031-09-07 17:00 America/Chicago', 4), ('b', 2, '2031-09-08 17:00 America/Chicago', 4),
               ('c', 3, '2031-09-09 17:00 America/Chicago', 4), ('d', 4, '2031-09-10 17:00 America/Chicago', 1),
               ('e', 5, now() - interval '1 hour', 4)) x(i, tno, d, cap);
insert into public.signups(session_id, player_id, character_id, status, confirmed_at, waitlist_rank) values
  ((s||'a')::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||'a')::uuid, (u||2)::uuid, (h||2)::uuid, 'confirmed', now(), null),
  ((s||'a')::uuid, (u||3)::uuid, (h||3)::uuid, 'confirmed', now(), null),
  ((s||'a')::uuid, (u||4)::uuid, (h||4)::uuid, 'confirmed', now(), null),
  ((s||'b')::uuid, (u||1)::uuid, (h||1)::uuid, 'confirmed', now(), null),
  ((s||'c')::uuid, (u||4)::uuid, (h||4)::uuid, 'confirmed', now(), null);

seats := 'select coalesce(string_agg(right(player_id::text,1), '' '' order by player_id), ''none'') from public.signups where status = ''confirmed'' and session_id = '''||s||'%s''';
msgs := 'select coalesce(string_agg(kind, '' '' order by kind), ''none'') from public.discord_messages where state = ''pending'' and profile_id = '''||u||'%s''';
body := 'select coalesce(string_agg(body, ''~'' order by kind), ''none'') from public.discord_messages where state = ''pending'' and profile_id = '''||u||'%s''';
sent := 'update public.discord_messages set state = ''sent'', sent_at = now(), attempts = 1 where state = ''pending'' and profile_id::text like '''||u||'_''';

-- ---- 1. places in a cancelled game
update public.sessions set status = 'cancelled' where id = (s||'a')::uuid;
perform pg_temp.t('everyone''s message about it is waiting', 'postgres', format(msgs, 1), 'session_cancelled');
perform pg_temp.t('ban: the question names only the game that is on', u||7, format('select string_agg(title, '','') from public.preview_ban(%L, ''global'')', u||1), 'ZZ B');
perform pg_temp.t('ban: one game counted', u||7, format('select public.ban_player(%L, ''global'')::text', u||1), '1');
perform pg_temp.t('ban: "cancelled" still goes out, next to the other one', 'postgres', format(msgs, 1), 'session_cancelled signup_removed');
perform pg_temp.t('ban: the message names only the game that is on', 'postgres', 'select (body like ''%ZZ B%'' and body not like ''%ZZ A%'')::text from public.discord_messages where kind = ''signup_removed'' and profile_id = '''||u||'1''', 'true');
perform pg_temp.t('archive: nothing to ask about', u||7, format('select count(*)::text from public.preview_archive(%L)', u||2), '0');
perform pg_temp.t('archive: no game counted', u||7, format('select public.archive_player(%L)::text', u||2), '0');
update public.sessions set starts_at = now() - interval '2 days', ends_at = now() - interval '2 days' + interval '3 hours' where id = (s||'a')::uuid;
perform pg_temp.t('block: nothing to ask about', u||5, format('select count(*)::text from public.preview_character_block(%L)', h||3), '0');
perform pg_temp.t('block, after the cancelled date', u||5, format('select (public.set_character_dm_block(%L, true)).dm_blocked::text', h||3), 'true');
update public.sessions set starts_at = '2031-09-07 17:00 America/Chicago', ends_at = '2031-09-07 20:00 America/Chicago' where id = (s||'a')::uuid;
update public.sessions set status = 'published' where id = (s||'a')::uuid;
perform pg_temp.t('restored: only 4 is back', 'postgres', format(seats, 'a'), '4');
execute sent;

-- ---- 2. another venue while cancelled
update public.sessions set status = 'cancelled' where id = (s||'c')::uuid;
execute sent;
update public.sessions set venue_id = ve2, table_id = (tb||6)::uuid where id = (s||'c')::uuid;
update public.sessions set description = 'x' where id = (s||'c')::uuid;
perform pg_temp.t('while cancelled: no message', 'postgres', format(msgs, 4), 'none');
update public.sessions set status = 'published' where id = (s||'c')::uuid;
perform pg_temp.t('back on: both venues', 'postgres', format(body, 4), '%it''s back on.%Old venue:** ZZ Gr Hall%New venue:** ZZ Gr Library, 1 Main St%You still have your seat%');
update public.sessions set status = 'cancelled' where id = (s||'c')::uuid;
perform pg_temp.t('cancelled again before that went out: nothing', 'postgres', format(msgs, 4), 'none');
update public.sessions set status = 'published' where id = (s||'c')::uuid;
perform pg_temp.t('...and back on: still both venues', 'postgres', format(body, 4), '%Old venue:** ZZ Gr Hall%New venue:** ZZ Gr Library%');
execute sent;
update public.sessions set status = 'cancelled', venue_id = ve, table_id = (tb||3)::uuid where id = (s||'c')::uuid;
execute sent;
update public.sessions set status = 'published' where id = (s||'c')::uuid;
perform pg_temp.t('cancelled and moved in one save', 'postgres', format(body, 4), '%back on.%Old venue:** ZZ Gr Library%New venue:** ZZ Gr Hall%');
execute sent;
update public.sessions set status = 'cancelled' where id = (s||'c')::uuid;
execute sent;
update public.sessions set venue_id = ve2, table_id = (tb||6)::uuid where id = (s||'c')::uuid;
update public.sessions set venue_id = ve, table_id = (tb||3)::uuid where id = (s||'c')::uuid;
update public.sessions set status = 'published' where id = (s||'c')::uuid;
perform pg_temp.t('moved and moved back: no venue', 'postgres', 'select (body like ''%back on%'' and body not like ''%venue%'')::text from public.discord_messages where state = ''pending'' and profile_id = '''||u||'4''', 'true');
execute sent;

-- ---- 3. one real person on the waitlist, one whose character is inactive
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values
  ((s||'d')::uuid, (u||6)::uuid, (h||6)::uuid, 'waitlist', 1), ((s||'d')::uuid, (u||4)::uuid, (h||4)::uuid, 'waitlist', 2);
perform private.advance_waitlist((s||'d')::uuid);
perform pg_temp.t('4 gets the offer and reads that the seat opens to anyone', 'postgres', format(body, 4), '%A seat has opened%the seat opens to anyone%');
perform pg_temp.t('meanwhile it is held', u||7, format('select (public.claim_seat(%L, %L)).status::text', s||'d', h||7), 'ERR: SEAT_HELD');
update public.waitlist_offers set expires_at = now() - interval '1 second' where session_id = (s||'d')::uuid;
perform private.advance_waitlist((s||'d')::uuid);
perform pg_temp.t('ignored: no second offer', 'postgres', format('select count(*)::text from public.waitlist_offers where session_id = %L and outcome = ''open''', s||'d'), '0');
update public.characters set active = true where id = (h||6)::uuid;
perform private.advance_waitlist((s||'d')::uuid);
perform pg_temp.t('6 is back: the opened seat stays open to anyone', u||7, format('select (public.claim_seat(%L, %L)).status::text', s||'d', h||7), 'confirmed');

-- ---- 4. attendance after a move
perform pg_temp.t('6 came without a seat', u||5, format('select public.save_attendance(%L, array[%L]::uuid[], ''{}'')::text', s||'e', u||6), '');
update public.characters set campaign_id = k2 where id = (h||6)::uuid;
perform pg_temp.t('character moved: can be saved again', u||5, format('select public.save_attendance(%L, array[%L]::uuid[], array[%L]::uuid[])::text', s||'e', u||4, u||6), '');
perform pg_temp.t('...with the new marks', 'postgres', format('select string_agg(right(player_id::text,1)||'':''||came, '' '' order by player_id) from public.attendance a join public.attendance_sheets h on h.id = a.sheet_id where h.session_id = %L', s||'e'), '4:true 6:false');
perform pg_temp.t('someone new still needs a character here', u||5, format('select public.save_attendance(%L, array[%L]::uuid[], ''{}'')::text', s||'e', u||8), 'ERR: ATTENDANCE_NOT_IN_CAMPAIGN');

-- ---- 5. an imported character over level 20
insert into public.character_import(discord_name, character_name, class1, class1_level, class2, class2_level) values
  ('zz_gr_9', 'Too High', 'Fighter', 12, 'Wizard', 12), ('zz_gr_9', 'Just Right', 'Fighter', 12, 'Wizard', 8);
perform pg_temp.t('first sign-in works', 'postgres', format($q$with x as (insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values (%L, 'zz-gr9@example.invalid', '{"full_name":"zz_gr_9","provider_id":"9789"}', '{"provider":"discord"}') returning id) select count(*)::text from x$q$, u||9), '1');
begin
  set constraints all immediate;
  insert into r(name, expect, got, ok) values ('...also at the end of it', '', '', true);
exception when others then
  insert into r(name, expect, got, ok) values ('...also at the end of it', '', sqlerrm, false);
end;
perform pg_temp.t('one row is marked, the other attached', 'postgres', 'select string_agg(state||'' ''||coalesce(message, ''''), '', '' order by character_name) from public.character_import where discord_name = ''zz_gr_9''', 'attached , error class levels add up to 24, more than 20');

-- ---- 6. today or tomorrow, for a message that waits until 12:00 AM
update public.waitlist_settings set quiet_from = '00:00:01', quiet_until = '00:00';
update public.profiles set waitlist_overnight = false, notify_openings = true where id = (u||5)::uuid;
update public.profiles set waitlist_overnight = true, notify_openings = true where id = (u||7)::uuid;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.i)::uuid, k, 'ZZ '||x.i, ve, (tb||x.tno)::uuid, (u||x.dm)::uuid, d, d + interval '3 hours', 4, 'published', '2025-01-01', '2025-01-01'
  from (values ('8', 1, 5), ('9', 2, 7)) x(i, tno, dm),
       (select (((now() at time zone 'America/Chicago')::date + 1) + time '17:00') at time zone 'America/Chicago' as d) y;
perform private.send_signup_messages();
perform pg_temp.t('read in the morning: today', 'postgres', 'select body from public.discord_messages where kind = ''signup_dm'' and body like ''%ZZ 8%''', '%you''re running it today.%');
perform pg_temp.t('sent at once: tomorrow', 'postgres', 'select body from public.discord_messages where kind = ''signup_dm'' and body like ''%ZZ 9%''', '%you''re running it tomorrow.%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

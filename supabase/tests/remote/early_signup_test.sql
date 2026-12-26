-- Early signup for regulars: test for a hosted Supabase project (dev only).
-- Same shape as attendance_history_test.sql: everything rolls back, and the
-- "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261226190000_early_signup.
-- Cast: 1 the DM; 2 and 3 regulars of campaign C (came 3 of 4 days); 4 and 5 not.
-- Sessions: c1 (one seat) and c2 of campaign C; e1 of campaign E, no history.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009c';  -- + 1..5: accounts
  h text := '93000000-0000-4000-8000-0000000000c';  -- + 2..5: their characters in C
  e4 text := '93000000-0000-4000-8000-0000000000e4'; -- 4's character in E
  s text := '94000000-0000-4000-8000-0000000000';   -- + c1, c2, e1: sessions
  c1 uuid := '94000000-0000-4000-8000-0000000000c1';
  c2 uuid := '94000000-0000-4000-8000-0000000000c2';
  e1 uuid := '94000000-0000-4000-8000-0000000000e1';
  claim text; joins text; cancel text; opens text; seats text; offers text;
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
insert into auth.users (id, email, raw_user_meta_data)
  select (u||g)::uuid, 'zz-es'||g||'@example.invalid', jsonb_build_object('full_name','zz_es_'||g,'provider_id','970'||g)
  from generate_series(1,5) g;
update public.profiles set role = 'dm' where id = (u||1)::uuid;
insert into public.venues(id, name, timezone) values ('90000000-0000-4000-8000-0000000000c1', 'ZZ Early Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values
 ('91000000-0000-4000-8000-0000000000c1','90000000-0000-4000-8000-0000000000c1','ZZ T1'),
 ('91000000-0000-4000-8000-0000000000c2','90000000-0000-4000-8000-0000000000c1','ZZ T2');
insert into public.campaigns(id, name, type_id)
  select ('92000000-0000-4000-8000-0000000000'||x)::uuid, 'ZZ Early '||x, t.id
  from public.campaign_types t, unnest(array['c1','e1']) x where t.key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values ('92000000-0000-4000-8000-0000000000c1', (u||1)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'ZZ ES '||g, '92000000-0000-4000-8000-0000000000c1' from generate_series(2,5) g;
insert into public.characters(id, owner_id, name, campaign_id)
  values (e4::uuid, (u||4)::uuid, 'ZZ ES E', '92000000-0000-4000-8000-0000000000e1');
insert into public.attendance_sheets(id, campaign_id, played_on)
  select ('95000000-0000-4000-8000-0000000000c'||g)::uuid, '92000000-0000-4000-8000-0000000000c1', date '2025-03-02' + g * 28 from generate_series(1,4) g;
insert into public.attendance(sheet_id, player_id, came)
  select ('95000000-0000-4000-8000-0000000000c'||x.d)::uuid, (u||x.p)::uuid, true
  from (values (1,2),(2,2),(3,2), (2,3),(3,3),(4,3), (1,4),(2,4)) x(d,p);
-- c2 and e1 are at the same time, at different tables
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  select (s||x.k)::uuid, ('92000000-0000-4000-8000-0000000000'||x.c)::uuid, 'ZZ '||x.k,
         '90000000-0000-4000-8000-0000000000c1', ('91000000-0000-4000-8000-0000000000'||x.t)::uuid,
         now() + x.days * interval '1 day', now() + x.days * interval '1 day' + interval '3 hours',
         x.cap, 'published', now() + interval '1 hour', now() + interval '2 days'
  from (values ('c1','c1','c1',4,1), ('c2','c1','c1',8,2), ('e1','e1','c2',8,2)) x(k,c,t,days,cap);

claim  := 'select (public.claim_seat('''||s||'%s'', ''%s'')).status::text';
joins  := 'select (public.join_waitlist('''||s||'%s'', ''%s'')).status::text';
cancel := 'select (public.cancel_signup((select id from public.signups where status = ''confirmed'' and player_id = auth.uid() and session_id = '''||s||'%s''))).status::text';
opens  := 'select coalesce(o.early, ''no'')||'' ''||case o.opens_at when b.priority_open_at then ''priority'' when b.general_open_at then ''general'' end'
       || ' from public.my_signup_openings(array['''||s||'%s''::uuid]) o join public.session_board b on b.id = o.session_id';
seats  := 'select string_agg(right(player_id::text,1)||'' ''||status, '', '' order by player_id) from public.signups where status <> ''cancelled'' and session_id = '''||s||'%s''';
offers := 'select string_agg(right(su.player_id::text,1), '','' order by su.player_id) from public.waitlist_offers o join public.signups su on su.id = o.signup_id where o.outcome = ''open'' and o.session_id = '''||s||'%s''';

-- ---- before the window
perform pg_temp.t('before: a regular cannot sign up', u||2, format(claim,'c1',h||2), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('before: nor can anyone else', u||4, format(claim,'c1',h||4), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('before: closed where nobody qualifies too', u||4, format(claim,'e1',e4), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('card: a regular gets the priority time', u||2, format(opens,'c1'), 'regular priority');
perform pg_temp.t('card: 2 of 4 days is not enough', u||4, format(opens,'c1'), 'no general');
perform pg_temp.t('card: nor is never', u||5, format(opens,'c1'), 'no general');
perform pg_temp.t('card: nobody qualifies, priority time for all', u||4, format(opens,'e1'), 'everyone priority');
perform pg_temp.t('card: signed out is refused', 'anon', format(opens,'c1'), 'ERR: permission denied%');
perform pg_temp.t('players cannot ask about others', u||4, 'select private.can_sign_up_now(x, '''||u||2||''')::text from public.sessions x limit 1', 'ERR: permission denied%');

-- ---- inside the window
update public.sessions set priority_open_at = now() - interval '1 hour' where id in (c1, c2, e1);
perform pg_temp.t('window: a non-regular cannot sign up', u||4, format(claim,'c1',h||4), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('window: a regular can', u||2, format(claim,'c1',h||2), 'confirmed');
perform pg_temp.t('window: full, a non-regular cannot wait either', u||4, format(joins,'c1',h||4), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('window: full, a regular can wait', u||3, format(joins,'c1',h||3), 'waitlist');
perform pg_temp.t('window: nobody qualifies, anyone can sign up', u||4, format(claim,'e1',e4), 'confirmed');
perform pg_temp.t('window: no seat is taken for anyone', 'postgres', format(seats,'c2'), '<null>');
perform pg_temp.t('window: a non-regular cannot switch in', u||4, 'select (public.switch_seat((select id from public.signups where player_id = auth.uid() and session_id = '''||e1||'''), '''||c2||''', '''||h||4||''')).status::text', 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('and keeps the old seat', 'postgres', format(seats,'e1'), '4 confirmed');

-- ---- the waitlist inside the window; 4 got in line first, before the DM moved the times
insert into public.signups(session_id, player_id, character_id, status, waitlist_rank) values (c1, (u||4)::uuid, (h||4)::uuid, 'waitlist', 0);
perform pg_temp.t('2 cancels', u||2, format(cancel,'c1'), 'cancelled');
perform pg_temp.t('the seat is offered to the regular, past 4', 'postgres', format(offers,'c1'), '3');
perform pg_temp.t('4 cannot take it', u||4, format(claim,'c1',h||4), 'ERR: SIGNUPS_NOT_OPEN_YET');
delete from public.signups where session_id = c1 and player_id = (u||4)::uuid;
update public.waitlist_offers set expires_at = now() - interval '1 minute', offered_at = now() - interval '5 hours' where session_id = c1 and outcome = 'open';
perform private.advance_waitlist(c1);
perform pg_temp.t('3, alone in line, ignored it: not offered again', 'postgres', format(offers,'c1'), '<null>');
perform pg_temp.t('the ignored seat is not for 4 yet', u||4, format(claim,'c1',h||4), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('it is for another regular', u||2, format(claim,'c1',h||2), 'confirmed');

-- ---- the priority time decides when the waitlist starts
update public.sessions set priority_open_at = now() + interval '1 hour' where id = c1;
perform pg_temp.t('a seat taken early stays when the window moves', 'postgres', format(seats,'c1'), '2 confirmed, 3 waitlist');
perform pg_temp.t('2 can cancel before the window', u||2, format(cancel,'c1'), 'cancelled');
delete from public.waitlist_offers where session_id = c1;
delete from private.waitlist_released where session_id = c1;
perform private.advance_waitlist(c1);
perform pg_temp.t('no offer before the window', 'postgres', format(offers,'c1'), '<null>');
update public.sessions set priority_open_at = now() - interval '1 minute' where id = c1;
perform pg_temp.t('the DM opens it: 3 gets an offer at once', 'postgres', format(offers,'c1'), '3');

-- ---- the DM's rule and times
perform pg_temp.t('the DM sets 2 of 4 for this session', u||1, 'update public.sessions set regular_n = 2, regular_m = 4 where id = '''||c2||''' returning ''ok''', 'ok');
perform pg_temp.t('4 is a regular there now', u||4, format(opens,'c2'), 'regular priority');
perform pg_temp.t('5 still is not', u||5, format(claim,'c2',h||5), 'ERR: SIGNUPS_NOT_OPEN_YET');
update public.sessions set priority_open_at = null where id = c2;
perform pg_temp.t('no priority time: regulars wait too', u||2, format(claim,'c2',h||2), 'ERR: SIGNUPS_NOT_OPEN_YET');
perform pg_temp.t('no priority time: nothing for the card', u||2, format(opens,'c2'), '<null>');
update public.sessions set priority_open_at = now() + interval '1 hour', general_open_at = null where id = c2;
perform pg_temp.t('no general time: open to everyone', u||5, format(claim,'c2',h||5), 'confirmed');

-- ---- after the general opening
update public.sessions set priority_open_at = now() - interval '2 days', general_open_at = now() - interval '1 minute' where id = c1;
perform pg_temp.t('open to all: 4 can wait', u||4, format(joins,'c1',h||4), 'waitlist');
perform pg_temp.t('open to all: nothing for the card', u||4, format(opens,'c1'), '<null>');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

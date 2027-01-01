-- Waitlist offers whose message can't be delivered: test for a hosted Supabase
-- project (dev only). Same shape as hand_over_test.sql: everything rolls back,
-- and the "error" starts with TEST_RESULTS. Every entry should have "ok": true.
-- Time can't pass inside one transaction, so the test moves timestamps instead.
-- Needs migration 20261230020000_undeliverable_offers.
-- One session with one seat, taken by 1. 2, 3 and 4 wait, in that order.
do $do$
declare
  u text := '00000000-0000-4000-8000-000000000d9';   -- + 1..5: accounts
  h text := 'd3000000-0000-4000-8000-0000000000c';   -- + 1..5: characters
  k uuid := 'd2000000-0000-4000-8000-0000000000c1';
  s text := 'd4000000-0000-4000-8000-0000000000c1';
  ve uuid := 'd0000000-0000-4000-8000-0000000000c1';
  held text; line text; claim text; leave text; last text; fail text; older text;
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
  select (u||g)::uuid, 'zz-un'||g||'@example.invalid',
         jsonb_build_object('full_name','zz_un_'||g,'provider_id','978'||g,'custom_claims',jsonb_build_object('global_name','ZZ Un '||g)), '{"provider":"discord"}'::jsonb
  from generate_series(1,5) g;
insert into public.venues(id, name, timezone) values (ve, 'ZZ Un Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('d1000000-0000-4000-8000-0000000000c1', ve, 'ZZ T1');
insert into public.campaigns(id, name, type_id) select k, 'ZZ Un', id from public.campaign_types where key = 'ongoing';
insert into public.characters(id, owner_id, name, campaign_id)
  select (h||g)::uuid, (u||g)::uuid, 'UN'||g, k from generate_series(1,5) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at)
  values (s::uuid, k, 'ZZ Un', ve, 'd1000000-0000-4000-8000-0000000000c1', '2031-09-07 17:00 America/Chicago', '2031-09-07 21:00 America/Chicago', 1, 'published', '2025-01-01', '2025-01-01');

held  := 'select coalesce(string_agg(right(ch.name,1), '','' order by ch.name), ''none'') from public.waitlist_offers o join public.signups su on su.id = o.signup_id join public.characters ch on ch.id = su.character_id where o.session_id = '''||s||''' and o.outcome = ''open''';
line  := 'select string_agg(right(ch.name,1), '','' order by su.waitlist_rank) from public.signups su join public.characters ch on ch.id = su.character_id where su.session_id = '''||s||''' and su.status = ''waitlist''';
claim := 'select status::text from public.claim_seat('''||s||''', '''||h||'%s'')';
leave := 'select status::text from public.cancel_signup((select id from public.signups where player_id = auth.uid() and session_id = '''||s||''' and status <> ''cancelled''))';
last  := 'select o.outcome from public.waitlist_offers o join public.signups su on su.id = o.signup_id where su.player_id = '''||u||'%s'' order by o.offered_at desc, o.closed_at desc limit 1';
-- What finish_discord_message() leaves behind when Discord refuses for good.
fail  := 'update public.discord_messages m set state = ''failed'', attempts = 1, last_error = ''discord_50007'' from public.waitlist_offers o where m.id = o.message_id and o.outcome = ''open'' and o.session_id = '''||s||'''';
-- Everything so far happened a minute ago.
older := 'with a as (update public.waitlist_offers set offered_at = offered_at - interval ''1 minute'', closed_at = closed_at - interval ''1 minute'' where session_id = '''||s||''' returning 1) update public.signups set confirmed_at = confirmed_at - interval ''1 minute'', cancelled_at = cancelled_at - interval ''1 minute'' where session_id = '''||s||'''';

perform pg_temp.t('1 takes the seat', u||1, format(claim, 1), 'confirmed');
perform pg_temp.t(g||' waits', u||g, 'select status::text from public.join_waitlist('''||s||''', '''||h||g||''')', 'waitlist') from generate_series(2,4) g;
perform pg_temp.t('1 cancels', u||1, leave, 'cancelled');
perform pg_temp.t('2 is offered the seat', 'postgres', held, '2');

-- ---- skipped
execute older;
execute fail;
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('2 can''t be reached: 3 is next', 'postgres', held, '3');
perform pg_temp.t('recorded', 'postgres', format(last, 2), 'unreachable');
perform pg_temp.t('2 keeps first place', 'postgres', line, '2,3,4');
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('no going back to 2', 'postgres', held, '3');

-- ---- a try that may still work changes nothing
update public.discord_messages m set state = 'pending', attempts = 2, last_error = 'discord_http_500'
  from public.waitlist_offers o where m.id = o.message_id and o.outcome = 'open' and o.session_id = s::uuid;
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('still being tried: 3 keeps the offer', 'postgres', held, '3');

-- ---- tried again for a later seat
execute older;
perform pg_temp.t('3 takes it', u||3, format(claim, 3), 'confirmed');
execute older;
perform pg_temp.t('3 cancels again', u||3, leave, 'cancelled');
perform pg_temp.t('a new seat: 2 is first again', 'postgres', held, '2');

-- ---- seen on the site although the message failed
execute fail;
perform pg_temp.t('2 can still take it', u||2, format(claim, 2), 'confirmed');
perform pg_temp.t('accepted', 'postgres', format(last, 2), 'accepted');

-- ---- nobody can be reached
execute older;
perform pg_temp.t('2 cancels', u||2, leave, 'cancelled');
perform pg_temp.t('4 is offered it, alone', 'postgres', held, '4');
perform pg_temp.t('5 has to wait', u||5, format(claim, 5), 'ERR: SEAT_HELD');
execute older;
execute fail;
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('4 can''t be reached: held for nobody', 'postgres', held, 'none');
perform pg_temp.t('the board shows a free seat', 'anon', 'select seats_left::text from public.session_board where id = '''||s||'''', '1');
perform pg_temp.t('4 is still in line', 'postgres', line, '4');
perform pg_temp.t('5 can take it', u||5, format(claim, 5), 'confirmed');

-- ---- a skipped player doesn't keep the rest cycling
execute older;
perform pg_temp.t('3 waits behind 4', u||3, 'select status::text from public.join_waitlist('''||s||''', '''||h||'3'')', 'waitlist');
perform pg_temp.t('5 cancels', u||5, leave, 'cancelled');
execute older;
execute fail;
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('4 skipped, 3 offered', 'postgres', held, '3');
perform pg_temp.t('3 is told it then opens to anyone', 'postgres', 'select (body like ''%the seat opens to anyone%'')::text from public.discord_messages where kind = ''waitlist_offer'' and profile_id = '''||u||'3'' order by created_at desc, state = ''pending'' desc limit 1', 'true');
execute older;
update public.waitlist_offers set expires_at = now() where session_id = s::uuid and outcome = 'open';
perform private.advance_waitlist(s::uuid);
perform pg_temp.t('3 ignored it: open to anyone', 'postgres', held, 'none');
perform pg_temp.t('4 can take it too', u||4, format(claim, 4), 'confirmed');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

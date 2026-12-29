-- discord_messages test for a hosted Supabase project (or a local Postgres).
-- One DO block that creates fake users, queues messages, takes them as the
-- sender would, and checks every result. It RAISES on purpose at the end so
-- everything rolls back: nothing is left behind and nothing is ever sent
-- (the sender can't see rows that were never committed). The "error" you get
-- back starts with TEST_RESULTS; every entry should have "ok": true.
-- Needs migration 20261222210000_discord_messages.
do $do$
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who in ('anon', 'service_role') then
    perform set_config('request.jwt.claims', json_build_object('role', p_who)::text, true);
    execute format('set local role %I', p_who);
  elsif p_who <> 'postgres' then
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

-- ---- fixtures: p1, p2 have Discord ids, p3 has none, a4 is an admin -----------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
 ('00000000-0000-4000-8000-0000000008a1','zz-dm1@example.invalid','{"full_name":"zz_dm_p1","provider_id":"9401"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a2','zz-dm2@example.invalid','{"full_name":"zz_dm_p2","provider_id":"9402"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a3','zz-dm3@example.invalid','{"full_name":"zz_dm_p3"}','{"provider":"discord"}'),
 ('00000000-0000-4000-8000-0000000008a4','zz-dm4@example.invalid','{"full_name":"zz_dm_a4","provider_id":"9404"}','{"provider":"discord"}');
update public.profiles set role = 'admin' where id = '00000000-0000-4000-8000-0000000008a4';

-- ---- who may do what -----------------------------------------------------------
perform pg_temp.t('signed out: test message refused', 'anon', $$select public.send_test_discord_message()::text$$, 'ERR: permission denied%');
perform pg_temp.t('player queues a test message', '00000000-0000-4000-8000-0000000008a1', $$select (public.send_test_discord_message() is not null)::text$$, 'true');
perform pg_temp.t('second tap within a minute -> TEST_TOO_SOON', '00000000-0000-4000-8000-0000000008a1', $$select public.send_test_discord_message()::text$$, 'ERR: TEST_TOO_SOON');
perform pg_temp.t('no Discord id -> NO_DISCORD_ID', '00000000-0000-4000-8000-0000000008a3', $$select public.send_test_discord_message()::text$$, 'ERR: NO_DISCORD_ID');
perform pg_temp.t('player reads own message', '00000000-0000-4000-8000-0000000008a1', $$select count(*)::text || ' ' || min(state) from public.discord_messages$$, '1 pending');
perform pg_temp.t('other player sees none of it', '00000000-0000-4000-8000-0000000008a2', $$select count(*)::text from public.discord_messages$$, '0');
perform pg_temp.t('admin sees it', '00000000-0000-4000-8000-0000000008a4', $$select count(*)::text from public.discord_messages where profile_id = '00000000-0000-4000-8000-0000000008a1'$$, '1');
perform pg_temp.t('signed out: can''t read messages', 'anon', $$select count(*)::text from public.discord_messages$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t insert a message', '00000000-0000-4000-8000-0000000008a1', $$insert into public.discord_messages(profile_id, kind, body) values ('00000000-0000-4000-8000-0000000008a2','test','x') returning 'inserted'$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t queue through the internal function', '00000000-0000-4000-8000-0000000008a1', $$select private.queue_discord_message('00000000-0000-4000-8000-0000000008a2','test','x')::text$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t claim a batch', '00000000-0000-4000-8000-0000000008a1', $$select count(*)::text from public.claim_discord_messages(10)$$, 'ERR: permission denied%');
perform pg_temp.t('admin can''t claim a batch either', '00000000-0000-4000-8000-0000000008a4', $$select count(*)::text from public.claim_discord_messages(10)$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t record a result', '00000000-0000-4000-8000-0000000008a1', $$select public.finish_discord_message(gen_random_uuid(), 1::smallint, 'sent')::text$$, 'ERR: permission denied%');
perform pg_temp.t('player can''t read the settings', '00000000-0000-4000-8000-0000000008a1', $$select count(*)::text from private.settings$$, 'ERR: permission denied%');

-- ---- sending ---------------------------------------------------------------------
perform pg_temp.t('sender takes it, with the Discord id', 'service_role', $$select discord_id || ' ' || attempt from public.claim_discord_messages(50) where discord_id = '9401'$$, '9401 1');
perform pg_temp.t('a second sender gets nothing', 'service_role', $$select count(*)::text from public.claim_discord_messages(50) where discord_id = '9401'$$, '0');
perform pg_temp.t('a result with the wrong attempt is ignored', 'service_role', $$select public.finish_discord_message((select id from public.discord_messages where profile_id = '00000000-0000-4000-8000-0000000008a1'), 2::smallint, 'sent')::text$$, 'false');
perform pg_temp.t('unknown outcome -> BAD_OUTCOME', 'service_role', $$select public.finish_discord_message(gen_random_uuid(), 1::smallint, 'maybe')::text$$, 'ERR: BAD_OUTCOME');
perform pg_temp.t('sent is recorded', 'service_role', $$select public.finish_discord_message((select id from public.discord_messages where profile_id = '00000000-0000-4000-8000-0000000008a1'), 1::smallint, 'sent')::text$$, 'true');
perform pg_temp.t('...with a time and no error', 'postgres', $$select state || ' ' || (sent_at is not null) || ' ' || (last_error is null) from public.discord_messages where profile_id = '00000000-0000-4000-8000-0000000008a1'$$, 'sent true true');

-- ---- retries ---------------------------------------------------------------------
insert into public.discord_messages (id, profile_id, kind, body) values
 ('80000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-0000000008a2','zz_retry','x');
perform pg_temp.t('retry: taken', 'service_role', $$select attempt::text from public.claim_discord_messages(50) where id = '80000000-0000-4000-8000-000000000001'$$, '1');
perform pg_temp.t('retry: goes back in the queue', 'service_role', $$select public.finish_discord_message('80000000-0000-4000-8000-000000000001', 1::smallint, 'retry', 'discord_rate_limit', 600)::text$$, 'true');
perform pg_temp.t('...waiting as long as Discord asked', 'postgres', $$select state || ' ' || (next_attempt_at = now() + interval '10 minutes') || ' ' || last_error from public.discord_messages where id = '80000000-0000-4000-8000-000000000001'$$, 'pending true discord_rate_limit');
perform pg_temp.t('...so it isn''t due yet', 'service_role', $$select count(*)::text from public.claim_discord_messages(50) where id = '80000000-0000-4000-8000-000000000001'$$, '0');
update public.discord_messages set next_attempt_at = now(), attempts = 4 where id = '80000000-0000-4000-8000-000000000001';
perform pg_temp.t('fifth try is taken', 'service_role', $$select attempt::text from public.claim_discord_messages(50) where id = '80000000-0000-4000-8000-000000000001'$$, '5');
perform pg_temp.t('fifth retry gives up', 'service_role', $$select public.finish_discord_message('80000000-0000-4000-8000-000000000001', 5::smallint, 'retry', 'discord_http_502')::text$$, 'true');
perform pg_temp.t('...as failed', 'postgres', $$select state from public.discord_messages where id = '80000000-0000-4000-8000-000000000001'$$, 'failed');

-- ---- a sender that died, deadlines, no Discord id ------------------------------------
insert into public.discord_messages (id, profile_id, kind, body, state, attempts, next_attempt_at, expires_at) values
 ('80000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000008a2','zz_dead','x','sending',1, now() - interval '1 second', null),
 ('80000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-0000000008a2','zz_dead','x','sending',5, now() - interval '1 second', null),
 ('80000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-0000000008a2','zz_late','x','pending',0, now() - interval '1 hour', now()),
 ('80000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-0000000008a3','zz_noid','x','pending',0, now(), null);
perform pg_temp.t('only the abandoned message is taken again', 'service_role', $$select string_agg(right(id::text, 1) || ':' || attempt, ',') from public.claim_discord_messages(50) where id::text like '80000000-%'$$, '2:2');
perform pg_temp.t('abandoned on the last try -> failed', 'postgres', $$select state || ' ' || last_error from public.discord_messages where id = '80000000-0000-4000-8000-000000000003'$$, 'failed no_result');
perform pg_temp.t('past its deadline -> expired, never sent', 'postgres', $$select state from public.discord_messages where id = '80000000-0000-4000-8000-000000000004'$$, 'expired');
perform pg_temp.t('no Discord id -> failed', 'postgres', $$select state || ' ' || last_error from public.discord_messages where id = '80000000-0000-4000-8000-000000000005'$$, 'failed no_discord_id');

-- ---- the hourly limit -------------------------------------------------------------------
update public.discord_messages set created_at = now() - interval '2 minutes' where kind = 'test' and profile_id = '00000000-0000-4000-8000-0000000008a1';
perform pg_temp.t('a minute later another test is fine', '00000000-0000-4000-8000-0000000008a1', $$select (public.send_test_discord_message() is not null)::text$$, 'true');
insert into public.discord_messages (profile_id, kind, body, created_at)
  select '00000000-0000-4000-8000-0000000008a1', 'test', 'x', now() - interval '30 minutes' from generate_series(1, 3);
update public.discord_messages set created_at = now() - interval '2 minutes' where kind = 'test' and created_at = now() and profile_id = '00000000-0000-4000-8000-0000000008a1';
perform pg_temp.t('sixth test in an hour -> TEST_TOO_SOON', '00000000-0000-4000-8000-0000000008a1', $$select public.send_test_discord_message()::text$$, 'ERR: TEST_TOO_SOON');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

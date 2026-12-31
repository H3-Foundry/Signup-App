-- The Discord sender's address: test for a hosted Supabase project (dev only).
-- Everything rolls back, so no request is ever made, and the "error" starts
-- with TEST_RESULTS. Every entry should have "ok": true.
-- Needs migrations up to 20261231210000_sender_address.
do $do$
declare
  p uuid := '00000000-0000-4000-8000-000000000e01';
  v_old bigint;
  calls text := 'select coalesce(string_agg(url, '' ''), ''none'') from net.http_request_queue where id > %s';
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

  -- Plain Postgres has no pg_net: a stand-in that only notes the address.
  if to_regnamespace('net') is null then
    execute 'create schema net';
    execute 'create table net.http_request_queue (id bigserial, url text)';
    execute $cf$create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 2000)
      returns bigint language sql as 'insert into net.http_request_queue(url) values ($1) returning id'$cf$;
  end if;

  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
    values (p, 'zz-sender@example.invalid', '{"full_name":"zz_sender","provider_id":"97901"}', '{"provider":"discord"}');
  delete from public.discord_messages;
  update private.channel_posts set skipped = true;
  delete from private.settings where key in ('project_url', 'sender_name');
  insert into private.settings(key, value) values ('project_url', 'https://zz.example.invalid'), ('sender_name', 'zz-name');
  select coalesce(max(id), 0) into v_old from net.http_request_queue;
  calls := format(calls, v_old);

  perform private.kick_discord_sender();
  perform pg_temp.t('nothing due: no call', 'postgres', calls, 'none');
  insert into public.discord_messages (profile_id, kind, body) values (p, 'test', 'x');
  delete from private.settings where key = 'sender_name';
  perform private.kick_discord_sender();
  perform pg_temp.t('no name set: no call', 'postgres', calls, 'none');
  perform pg_temp.t('the message waits', 'postgres', 'select state::text from public.discord_messages', 'pending');
  insert into private.settings(key, value) values ('sender_name', 'zz-name');
  perform private.kick_discord_sender();
  perform pg_temp.t('called at the name in the settings', 'postgres', calls, 'https://zz.example.invalid/functions/v1/zz-name');
  perform pg_temp.t('users can''t read the name', p::text, 'select value from private.settings where key = ''sender_name''', 'ERR: permission denied%');
  perform pg_temp.t('or call the sender', p::text, 'select private.kick_discord_sender()::text', 'ERR: permission denied%');

  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

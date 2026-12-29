-- Messages about new users, for a hosted Supabase project (dev only). One DO
-- block that creates fake users, then RAISES on purpose so everything rolls
-- back. Every entry in TEST_RESULTS should have "ok": true. Real
-- admins would be told about the fake users too; that is rolled back as well.
-- Needs migrations up to 20261229200000_discord_details_source.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009a';  -- 1 admin, 2 admin (overnight on), 3 admin with it off, 4 DM, 5 and 6 new
  who text; list text;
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

insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-nu'||g||'@example.invalid', jsonb_build_object('full_name','zz_nu_'||g,'provider_id','960'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,4) g;
update public.profiles set role = 'admin' where id in ((u||1)::uuid, (u||2)::uuid, (u||3)::uuid);
update public.profiles set role = 'dm' where id = (u||4)::uuid;
update public.profiles set waitlist_overnight = true where id = (u||2)::uuid;
delete from public.discord_messages where profile_id::text like u||'_';
delete from public.new_user_notices;
update public.waitlist_settings set quiet_from = '00:00:01', quiet_until = '00:00';  -- quiet all day

perform pg_temp.t('3 turns it off', u||3, 'update public.profiles set notify_new_users = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('not for someone else', u||4, 'update public.profiles set notify_new_users = false where id = '''||u||'1'' returning ''ok''', '<null>');

insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
  ((u||5)::uuid, 'zz-nu5@example.invalid', '{"full_name":"new_guy","provider_id":"9605","custom_claims":{"global_name":"New *Guy*"}}','{"provider":"discord"}');

who := 'select string_agg(right(profile_id::text,1) || case when next_attempt_at <= now() then '' now'' else '' later'' end, '','' order by profile_id) from public.discord_messages where kind = ''new_user'' and state = ''pending'' and profile_id::text like '''||u||'_''';
list := 'select string_agg(player_name || ''/'' || discord_username || ''/'' || unread, '','') from public.list_new_user_notices(%s)';
perform pg_temp.t('the account exists', 'postgres', 'select display_name from public.profiles where id = '''||u||'5''', 'New *Guy*');
perform pg_temp.t('admins are told, not 3 (off), 4 (DM) or 5; quiet hours unless asked', 'postgres', who, '1 later,2 now');
perform pg_temp.t('what it says', 'postgres', 'select body from public.discord_messages where kind = ''new_user'' and profile_id = '''||u||'1''', '**New \\*Guy\\*** has joined the signup app.'||chr(10)||'Discord name: new\\_guy'||chr(10)||'Joined: <t:'||floor(extract(epoch from now()))||':f>%turn these messages off%');
perform pg_temp.t('on an admin''s list, unread', u||1, format(list,'false'), 'New *Guy*/new_guy/true');
perform pg_temp.t('also with the Discord message off', u||3, format(list,'false'), 'New *Guy*/new_guy/true');
perform pg_temp.t('not for DMs', u||4, format(list,'false'), '<null>');
perform pg_temp.t('nor the number', u||4, 'select total || ''/'' || unread from public.count_new_user_notices()', '0/0');
perform pg_temp.t('the number', u||1, 'select total || ''/'' || unread from public.count_new_user_notices()', '1/1');
perform pg_temp.t('read', u||1, 'select public.mark_new_user_notices_read(array['''||u||'5'']::uuid[])::text', '%');
perform pg_temp.t('counts as read', u||1, 'select total || ''/'' || unread from public.count_new_user_notices()', '1/0');
perform pg_temp.t('only for 1', u||2, 'select total || ''/'' || unread from public.count_new_user_notices()', '1/1');
perform pg_temp.t('1 archives it', u||1, 'select public.archive_new_user_notice('''||u||'5'', true)::text', '%');
perform pg_temp.t('gone from the main list', u||1, format(list,'false'), '<null>');
perform pg_temp.t('on the archived list', u||1, format(list,'true'), 'New *Guy*/new_guy/false');
perform pg_temp.t('still there for 2', u||2, format(list,'false'), 'New *Guy*/new_guy/true');
perform pg_temp.t('1 moves it back', u||1, 'select public.archive_new_user_notice('''||u||'5'', false)::text', '%');
perform pg_temp.t('back on the main list', u||1, format(list,'false'), 'New *Guy*/new_guy/false');
perform pg_temp.t('a DM can''t archive', u||4, 'select public.archive_new_user_notice('''||u||'5'', true)::text', 'ERR: NOTICE_NOT_FOUND');
perform pg_temp.t('unknown entry', u||1, 'select public.archive_new_user_notice('''||u||'4'', true)::text', 'ERR: NOTICE_NOT_FOUND');
perform pg_temp.t('no direct access', u||1, 'select count(*)::text from public.new_user_notices', 'ERR: permission denied%');
perform pg_temp.t('1 turns it off: the waiting one is dropped', u||1, 'update public.profiles set notify_new_users = false where id = auth.uid() returning ''ok''', 'ok');
perform pg_temp.t('only that one', 'postgres', who, '2 now');

-- an account that didn't come from a Discord login starts without Discord details
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
  ((u||7)::uuid, 'zz-nu7@example.invalid', '{"full_name":"new_seven","provider_id":"9607"}', '{"provider":"email"}'),
  ((u||8)::uuid, 'zz-nu8@example.invalid', '{"full_name":"new_eight","provider_id":"9608"}', null);
perform pg_temp.t('email account: blank', 'postgres', 'select display_name||''/''||coalesce(discord_id,''-'')||''/''||coalesce(discord_username,''-'') from public.profiles where id = '''||u||'7''', 'Player/-/-');
perform pg_temp.t('unknown source: blank', 'postgres', 'select display_name||''/''||coalesce(discord_id,''-'')||''/''||coalesce(discord_username,''-'') from public.profiles where id = '''||u||'8''', 'Player/-/-');
perform pg_temp.t('a Discord login keeps its details', 'postgres', 'select display_name||''/''||discord_id||''/''||discord_username from public.profiles where id = '''||u||'5''', 'New *Guy*/9605/new_guy');

-- a failure here must not stop a login
drop table public.new_user_notice_status;
drop table public.new_user_notices;
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values ((u||6)::uuid, 'zz-nu6@example.invalid', '{"full_name":"new_six","provider_id":"9606"}','{"provider":"discord"}');
perform pg_temp.t('login works even if announcing fails', 'postgres', 'select display_name from public.profiles where id = '''||u||'6''', 'new_six');
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

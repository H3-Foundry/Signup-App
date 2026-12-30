-- Back to draft (hosted Supabase project, dev only, never prod). One DO block
-- that creates fake users and data, then RAISES on purpose so everything rolls
-- back. Every entry in TEST_RESULTS should have "ok": true.
-- Needs migrations up to 20261229210000_no_draft_with_players.
do $do$
declare
  u text := '00000000-0000-4000-8000-0000000009c';  -- 1 DM, 2 fill-in DM, 3 and 4 players
  ve uuid := '90000000-0000-4000-8000-0000000000f1';
  ca uuid := '92000000-0000-4000-8000-0000000000f1';
  a uuid := '94000000-0000-4000-8000-0000000000f1';  -- seat cap 1
  b uuid := '94000000-0000-4000-8000-0000000000f2';  -- nobody signs up
  st text := 'update public.sessions set status = %L where id = %L returning status::text';
  claim text := 'select status::text from public.claim_seat(%L, %L)';
begin
  execute $cf$create temp table r(n serial, name text, expect text, got text, ok boolean)$cf$;
  execute $cf$create function pg_temp.t(p_name text, p_who text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare g text;
begin
  if p_who = 'anon' then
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

insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  select (u||g)::uuid, 'zz-bd'||g||'@example.invalid', jsonb_build_object('full_name','zz_bd_'||g,'provider_id','977'||g), '{"provider":"discord"}'::jsonb
  from generate_series(1,4) g;
update public.profiles set role = 'dm' where id in ((u||1)::uuid, (u||2)::uuid);
insert into public.venues(id, name, timezone) values (ve, 'ZZ Bd Venue', 'America/Chicago');
insert into public.game_tables(id, venue_id, name) values ('91000000-0000-4000-8000-0000000000f1', ve, 'ZZ T1'), ('91000000-0000-4000-8000-0000000000f2', ve, 'ZZ T2');
insert into public.campaigns(id, name, type_id) select ca, 'ZZ Bd', id from public.campaign_types where key = 'ongoing';
insert into public.campaign_staff(campaign_id, profile_id) values (ca, (u||1)::uuid);
insert into public.characters(id, owner_id, name, campaign_id)
  select ('93000000-0000-4000-8000-0000000000f'||g)::uuid, (u||g)::uuid, 'ZZ Bd '||g, ca from generate_series(3,4) g;
insert into public.sessions(id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) values
 (a, ca, 'ZZ Bd A', ve, '91000000-0000-4000-8000-0000000000f1', (u||2)::uuid, now() + interval '9 days', now() + interval '9 days 3 hours', 1, 'published', now() - interval '2 days', now() - interval '1 day'),
 (b, ca, 'ZZ Bd B', ve, '91000000-0000-4000-8000-0000000000f2', null, now() + interval '9 days', now() + interval '9 days 3 hours', 1, 'published', now() - interval '2 days', now() - interval '1 day');

perform pg_temp.t('nobody signed up: back to draft works', u||1, format(st,'draft',b), 'draft');
perform pg_temp.t('and published again', u||1, format(st,'published',b), 'published');
perform pg_temp.t('3 takes the seat', u||3, format(claim,a,'93000000-0000-4000-8000-0000000000f3'), 'confirmed');
perform pg_temp.t('4 waits', u||4, 'select status::text from public.join_waitlist('''||a||''',''93000000-0000-4000-8000-0000000000f4'')', 'waitlist');
perform pg_temp.t('refused for the DM', u||1, format(st,'draft',a), 'ERR: SESSION_HAS_PLAYERS');
perform pg_temp.t('refused for the fill-in DM', u||2, format(st,'draft',a), 'ERR: SESSION_HAS_PLAYERS');
perform pg_temp.t('still published', u||1, format('select status::text from public.sessions where id = %L', a), 'published');
perform pg_temp.t('other changes still save', u||1, 'update public.sessions set title = ''ZZ Bd A2'', status = ''published'' where id = '''||a||''' returning title', 'ZZ Bd A2');
perform pg_temp.t('cancelling works', u||1, format(st,'cancelled',a), 'cancelled');
perform pg_temp.t('not from cancelled either', u||1, format(st,'draft',a), 'ERR: SESSION_HAS_PLAYERS');
perform pg_temp.t('a new session in its slot works', u||1, 'insert into public.sessions(campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, status, priority_open_at, general_open_at) select campaign_id, title, venue_id, table_id, starts_at, ends_at, seat_cap, ''draft'', now(), now() from public.sessions where id = '''||a||''' returning status::text', 'draft');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a and player_id = (u||3)::uuid;
perform pg_temp.t('only someone waiting: refused', u||1, format(st,'draft',a), 'ERR: SESSION_HAS_PLAYERS');
update public.signups set status = 'cancelled', cancelled_at = now() where session_id = a;
delete from public.sessions where campaign_id = ca and id not in (a, b);
perform pg_temp.t('everyone cancelled: draft works', u||1, format(st,'draft',a), 'draft');
  raise exception 'TEST_RESULTS %', (select json_agg(json_build_object('n',n,'ok',ok,'name',name,'got',got) order by n) from r);
end
$do$;

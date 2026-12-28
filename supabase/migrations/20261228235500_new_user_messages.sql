-- Tell admins when someone signs in to the app for the first time
-- (owner request, 2026-12-28): an entry on the Messages tab, and a Discord
-- message with its own switch, notify_new_users, on by default.
--
-- Admins only (owner decision): a new user has no campaign yet. Reading and
-- archiving are personal, as with the signup notes. The Discord message
-- follows "Message me between 10 PM and 9 AM too". Accounts that already exist
-- aren't announced.
-- Error code used: NOTICE_NOT_FOUND.
-- Needs 20261228234500_dm_reminders.

-- ---- 1. The switch ------------------------------------------------------------------
alter table public.profiles
  add column notify_new_users boolean not null default true;
grant update (notify_new_users) on public.profiles to authenticated;

-- Same as in 20261228234500, plus new users.
create or replace function private.drop_unwanted_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.discord_messages
  set state = 'expired'
  where profile_id = new.id and state = 'pending'
    and ((not new.notify_openings and kind in ('signup_opening', 'signup_reminder', 'signup_dm'))
         or (not new.notify_seats and kind like 'waitlist%')
         or (not new.notify_reminders and kind in ('dm_reminder', 'dm_roster_change'))
         or (not new.notify_new_users and kind = 'new_user'));
  return null;
end;
$$;
drop trigger drop_unwanted_messages on public.profiles;
create trigger drop_unwanted_messages
  after update of notify_openings, notify_seats, notify_reminders, notify_new_users on public.profiles
  for each row
  when ((old.notify_openings and not new.notify_openings)
        or (old.notify_seats and not new.notify_seats)
        or (old.notify_reminders and not new.notify_reminders)
        or (old.notify_new_users and not new.notify_new_users))
  execute function private.drop_unwanted_messages();

-- ---- 2. The entries, and who read or archived them ------------------------------------
create table public.new_user_notices (
  profile_id uuid primary key references public.profiles (id) on delete cascade,
  joined_at  timestamptz not null default now()
);
create table public.new_user_notice_status (
  notice_id   uuid not null references public.new_user_notices (profile_id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,   -- the reader
  read_at     timestamptz not null default now(),
  archived_at timestamptz,
  primary key (notice_id, profile_id)
);
create index on public.new_user_notice_status (profile_id);

-- No direct access and no policies: everything goes through the functions below.
alter table public.new_user_notices       enable row level security;
alter table public.new_user_notice_status enable row level security;
revoke all on public.new_user_notices, public.new_user_notice_status from public, anon, authenticated;
grant select, insert, update, delete on public.new_user_notices, public.new_user_notice_status to service_role;

-- ---- 3. When an account is created ------------------------------------------------------
-- A new user belongs to no venue, so times use the oldest venue's zone.
create function private.home_timezone()
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce((select timezone from public.venues order by created_at, id limit 1), 'America/Chicago');
$$;

create function private.announce_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  x      record;
  v_id   uuid;
  v_body text;
  v_site text;
begin
  insert into public.new_user_notices (profile_id, joined_at) values (new.id, new.created_at);

  select rtrim(value, '/') into v_site from private.settings where key = 'site_url';
  v_body := '**' || private.discord_plain(new.display_name) || '** has joined the signup app.'
    || E'\nDiscord name: ' || coalesce(private.discord_plain(new.discord_username), 'unknown')
    -- Discord shows this in each reader's own time zone.
    || E'\nJoined: <t:' || floor(extract(epoch from new.created_at))::bigint || ':f>'
    || coalesce(E'\nSee your messages here: <' || v_site || '/messages>', '')
    || E'\nYou can turn these messages off on your profile.';

  for x in
    select p.id, p.waitlist_overnight from public.profiles p
    where p.role = 'admin' and p.notify_new_users and p.id <> new.id
  loop
    v_id := private.queue_discord_message(x.id, 'new_user', v_body, now() + interval '3 days');
    if not x.waitlist_overnight then
      update public.discord_messages
      set next_attempt_at = private.waitlist_send_time(now(), now() + interval '3 days', private.home_timezone())
      where id = v_id;
    end if;
  end loop;
  return null;
exception when others then
  -- Runs while they log in for the first time: never stop that.
  raise warning 'announce_new_user failed for %: %', new.id, sqlerrm;
  return null;
end;
$$;
create trigger announce_new_user after insert on public.profiles
  for each row execute function private.announce_new_user();

-- ---- 4. Functions for the Messages page ----------------------------------------------------
-- Newest first. Only admins get rows.
create function public.list_new_user_notices(p_archived boolean default false)
returns table (id uuid, player_name text, discord_username text, joined_at timestamptz,
               timezone text, unread boolean)
language sql stable security definer
set search_path = ''
as $$
  select n.profile_id, p.display_name, p.discord_username, n.joined_at,
         private.home_timezone(), st.notice_id is null
  from public.new_user_notices n
  join public.profiles p on p.id = n.profile_id
  left join public.new_user_notice_status st
    on st.notice_id = n.profile_id and st.profile_id = (select auth.uid())
  where (select private.is_admin())
    and (st.archived_at is not null) = coalesce(p_archived, false)
  order by n.joined_at desc, n.profile_id;
$$;

create function public.count_new_user_notices()
returns table (total int, unread int)
language sql stable security definer
set search_path = ''
as $$
  select count(*)::int, (count(*) filter (where st.notice_id is null))::int
  from public.new_user_notices n
  left join public.new_user_notice_status st
    on st.notice_id = n.profile_id and st.profile_id = (select auth.uid())
  where (select private.is_admin()) and st.archived_at is null;
$$;

create function public.mark_new_user_notices_read(p_ids uuid[])
returns void
language sql security definer
set search_path = ''
as $$
  insert into public.new_user_notice_status (notice_id, profile_id)
  select n.profile_id, (select auth.uid())
  from public.new_user_notices n
  where n.profile_id = any (p_ids) and (select private.is_admin())
  on conflict (notice_id, profile_id) do nothing;
$$;

-- true = archive, false = move back. Either way it counts as read.
create function public.archive_new_user_notice(p_id uuid, p_archived boolean)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if not private.is_admin()
     or not exists (select 1 from public.new_user_notices where profile_id = p_id) then
    raise exception 'NOTICE_NOT_FOUND';
  end if;
  insert into public.new_user_notice_status (notice_id, profile_id, archived_at)
  values (p_id, (select auth.uid()), case when p_archived then now() end)
  on conflict (notice_id, profile_id) do update set archived_at = excluded.archived_at;
end;
$$;

revoke execute on function private.home_timezone(), private.announce_new_user()
  from public, anon, authenticated;
revoke execute on function
  public.list_new_user_notices(boolean), public.count_new_user_notices(),
  public.mark_new_user_notices_read(uuid[]), public.archive_new_user_notice(uuid, boolean)
  from public, anon;
grant execute on function
  public.list_new_user_notices(boolean), public.count_new_user_notices(),
  public.mark_new_user_notices_read(uuid[]), public.archive_new_user_notice(uuid, boolean)
  to authenticated, service_role;

-- =============================================================================
-- A DM's own list of regulars (owner decisions, 2026-12-31)
--
--   * A campaign's DMs and admins can list its regulars by hand. While anyone
--     is on the list, it replaces attendance: only listed players are regulars.
--     With nobody listed, attendance decides, exactly as before.
--   * Any player can be listed, with or without a character in the campaign,
--     except someone who is banned there.
--   * An entry can have a last day. It counts for games up to and including
--     that day; without one it counts until it is removed.
--   * Only the campaign's DMs and admins can see the list.
--   * Listed players get what regulars already get (early signup, messages,
--     keeping their seat first when a cap is lowered). No seat is held.
--
-- How it fits together, so more ways to choose regulars can be added:
--   private.regular_by_attendance()   the attendance rule, unchanged (renamed)
--   private.regular_by_list()         the DM's list
--   private.regular_status()          decides between them. Everything else
--                                     (signup, messages, posts, caps) asks only
--                                     this one, so a new way is added here.
--
-- An entry of a banned player rests while the ban lasts: it isn't shown and
-- doesn't count, so a list of only banned players doesn't shut everyone out.
--
-- Error codes: NOT_ALLOWED, CAMPAIGN_NOT_FOUND, REGULAR_NOT_AVAILABLE,
--   REGULAR_END_PAST, REGULAR_NOT_LISTED
-- Needs 20261229010000_bans and 20261229050000_archive_players.
-- =============================================================================

-- ---- 1. The table ----------------------------------------------------------------
create table public.campaign_regulars (
  id          uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.campaigns (id) on delete cascade,
  player_id   uuid not null references public.profiles (id) on delete cascade,
  ends_on     date,               -- last day it counts; null = until removed
  added_by    uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (campaign_id, player_id)
);
create index campaign_regulars_player   on public.campaign_regulars (player_id);
create index campaign_regulars_added_by on public.campaign_regulars (added_by);

create trigger set_updated_at before update on public.campaign_regulars
  for each row execute function private.set_updated_at();

-- No direct access and no policies: everything goes through the functions below.
alter table public.campaign_regulars enable row level security;
revoke all on public.campaign_regulars from public, anon, authenticated;
grant select, insert, update, delete on public.campaign_regulars to service_role;

-- ---- 2. Who is a regular -------------------------------------------------------------
alter function private.regular_status(uuid, uuid) rename to regular_by_attendance;

-- in_force: someone on the list counts on the session's date (venue time).
create function private.regular_by_list(p_session_id uuid, p_player_id uuid)
returns table (in_force boolean, is_regular boolean)
language sql stable security definer
set search_path = ''
as $$
  select count(*) > 0, coalesce(bool_or(cr.player_id = p_player_id), false)
  from public.sessions s
  join public.venues v on v.id = s.venue_id
  join public.campaign_regulars cr on cr.campaign_id = s.campaign_id
  where s.id = p_session_id
    and (cr.ends_on is null or cr.ends_on >= (s.starts_at at time zone v.timezone)::date)
    and not private.is_banned(cr.player_id, s.campaign_id);
$$;

-- Same columns as before. The first four always describe attendance.
create function private.regular_status(p_session_id uuid, p_player_id uuid)
returns table (rule_n int, rule_m int, days_counted int, days_attended int,
               is_regular boolean, nobody_qualifies boolean)
language sql stable security definer
set search_path = ''
as $$
  select a.rule_n, a.rule_m, a.days_counted, a.days_attended,
         case when l.in_force then l.is_regular else a.is_regular end,
         not l.in_force and a.nobody_qualifies
  from private.regular_by_attendance(p_session_id, p_player_id) a
  cross join private.regular_by_list(p_session_id, p_player_id) l;
$$;

-- ---- 3. The campaign's manage page ------------------------------------------------------
-- Today where the campaign usually plays.
create function private.campaign_today(p_campaign_id uuid)
returns date
language sql stable security definer
set search_path = ''
as $$
  select (now() at time zone coalesce(
    (select v.timezone from public.campaigns c
     join public.game_tables t on t.id = c.usual_table_id
     join public.venues v on v.id = t.venue_id
     where c.id = p_campaign_id), 'America/Chicago'))::date;
$$;

create function private.check_regulars_access(p_campaign_id uuid)
returns void
language plpgsql stable
set search_path = ''
as $$
begin
  if not (private.is_admin() or private.is_campaign_staff(p_campaign_id)) then
    raise exception 'NOT_ALLOWED';
  end if;
  perform 1 from public.campaigns where id = p_campaign_id;
  if not found then
    raise exception 'CAMPAIGN_NOT_FOUND';
  end if;
end;
$$;

create function public.list_campaign_regulars(p_campaign_id uuid)
returns table (player_id uuid, display_name text, characters text, ends_on date, ended boolean)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.check_regulars_access(p_campaign_id);
  return query
  select p.id, p.display_name,
         (select string_agg(ch.name, ', ' order by ch.name) from public.characters ch
          where ch.owner_id = p.id and ch.campaign_id = p_campaign_id),
         cr.ends_on, coalesce(cr.ends_on < private.campaign_today(p_campaign_id), false)
  from public.campaign_regulars cr
  join public.profiles p on p.id = cr.player_id
  where cr.campaign_id = p_campaign_id
    and not private.is_banned(p.id, p_campaign_id)
  order by lower(p.display_name), p.id;
end;
$$;

-- Who can still be added: first those with a character in the campaign, then
-- everyone else. Archived people are left out, as in other lists.
create function public.list_regular_candidates(p_campaign_id uuid)
returns table (player_id uuid, display_name text, characters text)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.check_regulars_access(p_campaign_id);
  return query
  select p.id, p.display_name, ch.names
  from public.profiles p
  left join lateral (
    select string_agg(c.name, ', ' order by c.name) as names
    from public.characters c
    where c.owner_id = p.id and c.campaign_id = p_campaign_id
  ) ch on true
  where p.archived_at is null
    and not exists (select 1 from public.campaign_regulars cr
                    where cr.campaign_id = p_campaign_id and cr.player_id = p.id)
    and not private.is_banned(p.id, p_campaign_id)
  order by ch.names is null, lower(p.display_name), p.id;
end;
$$;

-- Adds a player. add_campaign_regular() on someone already listed only sets the
-- last day, so two DMs adding the same player don't get an error.
create function public.add_campaign_regular(p_campaign_id uuid, p_player_id uuid, p_ends_on date default null)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.check_regulars_access(p_campaign_id);
  if p_ends_on < private.campaign_today(p_campaign_id) then
    raise exception 'REGULAR_END_PAST';
  end if;
  -- One neutral answer: a co-DM's bans are private.
  perform 1 from public.profiles where id = p_player_id and archived_at is null;
  if not found or private.is_banned(p_player_id, p_campaign_id) then
    raise exception 'REGULAR_NOT_AVAILABLE';
  end if;
  insert into public.campaign_regulars (campaign_id, player_id, ends_on, added_by)
  values (p_campaign_id, p_player_id, p_ends_on, auth.uid())
  on conflict (campaign_id, player_id) do update set ends_on = excluded.ends_on;
end;
$$;

create function public.set_regular_end(p_campaign_id uuid, p_player_id uuid, p_ends_on date)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.check_regulars_access(p_campaign_id);
  if p_ends_on < private.campaign_today(p_campaign_id) then
    raise exception 'REGULAR_END_PAST';
  end if;
  update public.campaign_regulars set ends_on = p_ends_on
  where campaign_id = p_campaign_id and player_id = p_player_id;
  if not found then
    raise exception 'REGULAR_NOT_LISTED';
  end if;
end;
$$;

create function public.remove_campaign_regular(p_campaign_id uuid, p_player_id uuid)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.check_regulars_access(p_campaign_id);
  delete from public.campaign_regulars
  where campaign_id = p_campaign_id and player_id = p_player_id;
end;
$$;

-- ---- 4. Permissions -------------------------------------------------------------------------
revoke execute on function
  private.regular_status(uuid, uuid),
  private.regular_by_attendance(uuid, uuid),
  private.regular_by_list(uuid, uuid),
  private.campaign_today(uuid),
  private.check_regulars_access(uuid)
  from public, anon, authenticated;
revoke execute on function
  public.list_campaign_regulars(uuid),
  public.list_regular_candidates(uuid),
  public.add_campaign_regular(uuid, uuid, date),
  public.set_regular_end(uuid, uuid, date),
  public.remove_campaign_regular(uuid, uuid)
  from public, anon;
grant execute on function
  public.list_campaign_regulars(uuid),
  public.list_regular_candidates(uuid),
  public.add_campaign_regular(uuid, uuid, date),
  public.set_regular_end(uuid, uuid, date),
  public.remove_campaign_regular(uuid, uuid)
  to authenticated, service_role;

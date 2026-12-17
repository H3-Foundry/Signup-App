-- =============================================================================
-- D&D Signup App: Phase 1 schema
-- =============================================================================
-- Scope: profiles, characters (+ character_classes), campaigns (+ campaign_types,
-- campaign_staff, campaign_players, participation_statuses), game_tables, venues,
-- sessions, signups, character_import (spreadsheet holding table), plus the
-- atomic seat-claim function and row-level security.
--
-- Reviewed by the owner as a draft through four revisions (2026-12-13 to
-- 2026-12-17). Design notes and known gaps: docs/schema-review-notes.md.
--
-- Target: Supabase Postgres (15+). Uses NULLS NOT DISTINCT (PG15+) and btree_gist.
-- Conventions:
--   * every table has a generated uuid id, created_at, updated_at
--   * fixed value sets are enums; lists the owner may extend are lookup tables
--   * internal helpers and trigger functions live in schema "private" (not
--     exposed by the Data API); the callable API functions are in public
--   * all times are timestamptz (stored UTC); the venue's IANA time zone is
--     used for display and for computing default open times
--   * tables are private by default (RLS on, broad grants revoked); public data
--     is exposed through narrow, read-only views
--   * players never INSERT/UPDATE signups directly; they call claim_seat() and
--     cancel_signup(), which run in one transaction with row locks
-- =============================================================================

-- In Supabase, extensions live in the "extensions" schema.
create extension if not exists btree_gist with schema extensions;

-- Internal helpers, trigger functions and import internals live in a "private"
-- schema. It is not exposed through Supabase's Data API, so none of these can
-- be called as /rpc endpoints. The callable API (claim_seat etc.) stays in public.
create schema if not exists private;
revoke all on schema private from public;
-- anon/authenticated need USAGE so RLS policies can call the is_* helpers.
grant usage on schema private to anon, authenticated;

-- -----------------------------------------------------------------------------
-- Enums
-- -----------------------------------------------------------------------------
create type public.site_role         as enum ('player', 'dm', 'admin');
create type public.notification_pref as enum ('discord', 'email', 'both');
create type public.session_status    as enum ('draft', 'published', 'cancelled');
-- 'waitlist' is defined now so phase 2 needs no enum change; phase 1 never writes it.
create type public.signup_status     as enum ('confirmed', 'waitlist', 'cancelled');

-- -----------------------------------------------------------------------------
-- Shared trigger: keep updated_at current
-- -----------------------------------------------------------------------------
create function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- -----------------------------------------------------------------------------
-- profiles: 1:1 with auth.users, keyed on the auth user id (not the Discord id)
-- -----------------------------------------------------------------------------
create table public.profiles (
  id                uuid primary key references auth.users (id) on delete cascade,
  display_name      text not null check (length(btrim(display_name)) between 1 and 64),
  discord_id        text unique,          -- Discord snowflake, as text
  discord_username  text,
  email             text,                 -- copied from auth at signup; verified in phase 3
  notification_pref public.notification_pref not null default 'discord',
  role              public.site_role not null default 'player',
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- venues and game_tables
-- -----------------------------------------------------------------------------
create table public.venues (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  address    text,
  timezone   text not null,               -- IANA name, e.g. 'America/New_York'; no default on purpose
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.game_tables (
  id         uuid primary key default gen_random_uuid(),
  venue_id   uuid not null references public.venues (id),
  name       text not null,               -- 'Table 1', 'Table 2', ...
  sort_order smallint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (venue_id, name),
  unique (id, venue_id)                   -- target for the composite FK on sessions
);

-- -----------------------------------------------------------------------------
-- campaign_types: lookup table, so a new type is one INSERT (admin), not a migration
-- -----------------------------------------------------------------------------
create table public.campaign_types (
  id          uuid primary key default gen_random_uuid(),
  key         text not null unique check (key ~ '^[a-z][a-z0-9_]*$'),  -- stable code used by the app
  label       text not null,                                           -- shown to people; safe to rename
  sort_order  smallint not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

insert into public.campaign_types (key, label, sort_order) values
  ('ongoing',    'Ongoing',            10),
  ('sporadic',   'Sporadic',           20),
  ('short_term', 'Short-term',         30),
  ('seasonal',   'Seasonal adventure', 40),
  ('one_shot',   'One-shot',           50);

-- -----------------------------------------------------------------------------
-- campaigns and campaign_staff
-- -----------------------------------------------------------------------------
create table public.campaigns (
  id                        uuid primary key default gen_random_uuid(),
  name                      text not null unique,
  type_id                   uuid not null references public.campaign_types (id),
  usual_table_id            uuid references public.game_tables (id),
  -- Regular rule: attended N of last M sessions. NULL = use the system default (phase 2).
  regular_n                 smallint check (regular_n > 0),
  regular_m                 smallint check (regular_m > 0),
  -- Default open timing, relative to the session's local date at the venue.
  -- e.g. priority 3 days before at 00:00 (Thursday for a Sunday game),
  --      general 0 days before at 10:01.
  -- NULL = no default; sessions then open immediately unless the DM sets a time.
  priority_open_days_before smallint check (priority_open_days_before >= 0),
  priority_open_time        time,
  general_open_days_before  smallint check (general_open_days_before >= 0),
  general_open_time         time,
  created_by                uuid references public.profiles (id) on delete set null,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  check (regular_n is null or regular_m is null or regular_n <= regular_m),
  check ((priority_open_days_before is null) = (priority_open_time is null)),
  check ((general_open_days_before  is null) = (general_open_time  is null))
);

create table public.campaign_staff (
  id          uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.campaigns (id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (campaign_id, profile_id)
);
create index on public.campaign_staff (profile_id);

-- -----------------------------------------------------------------------------
-- characters: players add, rename, (de)activate; never delete
-- A character belongs to at most one campaign, so "inactive in that campaign"
-- is the character's own active flag. Either the owner or a DM of the
-- character's campaign can change it; who and when are recorded.
-- Attendance/participation is tracked per PLAYER (campaign_players, and the
-- phase 4 attendance table), never per character.
-- -----------------------------------------------------------------------------
create table public.characters (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null references public.profiles (id) on delete cascade,
  name        text not null check (length(btrim(name)) between 1 and 64),
  species     text,
  campaign_id uuid references public.campaigns (id) on delete set null,
  active      boolean not null default true,
  active_changed_by uuid references public.profiles (id) on delete set null,  -- null = owner at creation, import or system
  active_changed_at timestamptz,
  -- DM block: separate from active so the player can't undo it. Only the
  -- campaign's DMs or admins can set or lift it (set_character_dm_block()).
  -- Note: the owner can read these columns on their own character.
  dm_blocked        boolean not null default false,
  dm_blocked_by     uuid references public.profiles (id) on delete set null,
  dm_blocked_at     timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (id, owner_id)                   -- target for the composite FK on signups
);
-- At most one character of a given name per player per campaign (case-insensitive).
-- NULLS NOT DISTINCT: a player's characters with no campaign also can't share a name.
create unique index characters_owner_campaign_name_uq
  on public.characters (owner_id, campaign_id, lower(name)) nulls not distinct;
create index on public.characters (campaign_id);

create function private.stamp_character_active()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.active is distinct from old.active then
    new.active_changed_by := auth.uid();
    new.active_changed_at := now();
  end if;
  return new;
end;
$$;

create trigger stamp_character_active
  before update of active on public.characters
  for each row execute function private.stamp_character_active();

-- DM block: a DM of the character's campaign, or an admin, sets or lifts it.
-- The owner has no grant on these columns, so a plain UPDATE can't touch them.
create function public.set_character_dm_block(p_character_id uuid, p_blocked boolean)
returns public.characters
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_char public.characters;
begin
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  if not (private.is_admin()
          or (v_char.campaign_id is not null and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  update public.characters
  set dm_blocked    = p_blocked,
      dm_blocked_by = auth.uid(),
      dm_blocked_at = now()
  where id = p_character_id
  returning * into v_char;
  return v_char;
end;
$$;

-- A DM of the character's campaign (or an admin) marks it active/inactive.
-- A function rather than an UPDATE policy so DMs can change ONLY this column,
-- not rename or re-assign players' characters.
create function public.set_character_active(p_character_id uuid, p_active boolean)
returns public.characters
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_char public.characters;
begin
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  if not (private.is_admin()
          or v_char.owner_id = auth.uid()
          or (v_char.campaign_id is not null and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  update public.characters set active = p_active where id = p_character_id
  returning * into v_char;
  return v_char;
end;
$$;

-- -----------------------------------------------------------------------------
-- character_classes: one row per class (multiclass). Total level is NOT stored;
-- it is the sum of class_level, so it can never disagree with the classes.
-- subclass is the current one only (AL allows changing it at level-up); no history.
-- -----------------------------------------------------------------------------
create table public.character_classes (
  id           uuid primary key default gen_random_uuid(),
  character_id uuid not null references public.characters (id) on delete cascade,
  position     smallint not null check (position between 1 and 20),  -- 1 = first class taken
  class_name   text not null check (length(btrim(class_name)) between 1 and 40),
  subclass     text check (length(subclass) <= 60),
  class_level  smallint not null check (class_level between 1 and 20),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (character_id, position) deferrable initially deferred,  -- lets the app reorder in one transaction
  unique (character_id, class_name)
);

-- Total level across classes is capped at 20 (checked per character after each change).
create function private.check_character_total_level()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_total int;
begin
  select coalesce(sum(class_level), 0) into v_total
  from public.character_classes where character_id = new.character_id;
  if v_total > 20 then
    raise exception 'TOTAL_LEVEL_OVER_20' using detail = format('total would be %s', v_total);
  end if;
  return null;
end;
$$;

create constraint trigger check_total_level
  after insert or update on public.character_classes
  deferrable initially deferred
  for each row execute function private.check_character_total_level();

-- Characters with their derived total level and a display string like
-- 'Fighter 3 (Battle Master) / Rogue 2'. security_invoker: callers see only
-- the characters RLS lets them see.
create view public.character_summary
with (security_invoker = true) as
select
  ch.*,
  coalesce(cc.total_level, 0) as total_level,
  cc.classes_text
from public.characters ch
left join lateral (
  select
    sum(x.class_level)::int as total_level,
    string_agg(x.class_name || ' ' || x.class_level
               || coalesce(' (' || x.subclass || ')', ''), ' / ' order by x.position) as classes_text
  from public.character_classes x
  where x.character_id = ch.id
) cc on true;

-- -----------------------------------------------------------------------------
-- participation_statuses + campaign_players
-- Participation status describes a PLAYER's attendance in a CAMPAIGN, so it
-- lives on the player-campaign pair, not on a character. Value only: no
-- priority logic is attached to it (that is a separate discussion).
-- -----------------------------------------------------------------------------
create table public.participation_statuses (
  id          uuid primary key default gen_random_uuid(),
  key         text not null unique check (key ~ '^[a-z][a-z0-9_]*$'),
  label       text not null,
  description text,
  sort_order  smallint not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

insert into public.participation_statuses (key, label, description, sort_order) values
  ('regular',      'Regular',      'Expected to participate in >75% of all campaign sessions.', 10),
  ('semi_regular', 'Semi-Regular', 'Expected to participate in up to but likely not more than 75% of all campaign sessions.', 20),
  ('irregular',    'Irregular',    'Expected to participate in up to but likely not more than 50% of all campaign sessions.', 30),
  ('infrequent',   'Infrequent',   'Expected to participate in up to but likely not more than 25% of all campaign sessions.', 40),
  ('unknown',      'Unknown',      'Participation rate very low, but NOT less than 0%.', 50),
  -- Player level only. An inactive CHARACTER is characters.active = false.
  ('inactive',     'Inactive',     'Player is expected to have abandoned the campaign.', 60),
  ('tbd',          'TBD',          'New player, attendance trends are To Be Determined.', 70);

create table public.campaign_players (
  id                      uuid primary key default gen_random_uuid(),
  campaign_id             uuid not null references public.campaigns (id) on delete cascade,
  player_id               uuid not null references public.profiles (id) on delete cascade,
  participation_status_id uuid not null references public.participation_statuses (id),
  status_set_by           uuid references public.profiles (id) on delete set null,  -- null = import/system
  status_set_at           timestamptz not null default now(),
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  unique (campaign_id, player_id)
);
create index on public.campaign_players (player_id);

-- Record who set the status and when, whenever it changes.
create function private.stamp_participation_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' or new.participation_status_id is distinct from old.participation_status_id then
    new.status_set_by := auth.uid();
    new.status_set_at := now();
  end if;
  return new;
end;
$$;

create trigger stamp_participation_status
  before insert or update on public.campaign_players
  for each row execute function private.stamp_participation_status();

-- -----------------------------------------------------------------------------
-- sessions
-- -----------------------------------------------------------------------------
create table public.sessions (
  id               uuid primary key default gen_random_uuid(),
  campaign_id      uuid not null references public.campaigns (id),
  title            text not null,         -- defaults to campaign name (trigger below)
  venue_id         uuid not null references public.venues (id),
  table_id         uuid not null,
  dm_id            uuid references public.profiles (id) on delete set null,  -- per session, for fill-ins
  starts_at        timestamptz not null,
  ends_at          timestamptz not null,
  seat_cap         smallint not null check (seat_cap between 1 and 50),
  min_level        smallint check (min_level between 1 and 20),  -- null = no minimum
  max_level        smallint check (max_level between 1 and 20),  -- null = no maximum
  description      text,
  status           public.session_status not null default 'draft',
  priority_open_at timestamptz,
  general_open_at  timestamptz,
  recap            text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  -- the table must be at the session's venue
  foreign key (table_id, venue_id) references public.game_tables (id, venue_id),
  check (ends_at > starts_at),
  check (min_level is null or max_level is null or min_level <= max_level),
  check (priority_open_at is null or general_open_at is null or priority_open_at <= general_open_at),
  check (general_open_at is null or general_open_at < starts_at),
  -- Two non-cancelled sessions can't use the same table at overlapping times.
  -- '[)' range: a session ending at 21:00 doesn't clash with one starting at 21:00.
  constraint sessions_no_table_overlap exclude using gist (
    table_id with =,
    tstzrange(starts_at, ends_at, '[)') with &&
  ) where (status <> 'cancelled')
);
create index on public.sessions (campaign_id);
create index on public.sessions (starts_at);

-- -----------------------------------------------------------------------------
-- signups
-- -----------------------------------------------------------------------------
create table public.signups (
  id           uuid primary key default gen_random_uuid(),
  session_id   uuid not null references public.sessions (id),
  player_id    uuid not null references public.profiles (id),
  character_id uuid not null,
  status       public.signup_status not null,
  note_to_dm   text check (length(note_to_dm) <= 1000),
  confirmed_at timestamptz,
  cancelled_at timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  -- the character must belong to the signing player
  foreign key (character_id, player_id) references public.characters (id, owner_id),
  check ((status = 'cancelled') = (cancelled_at is not null))
);
-- One live signup per player per session. Cancelled rows are kept as history,
-- so a player who cancels and signs up again gets a new row.
create unique index signups_one_live_per_player_session
  on public.signups (session_id, player_id) where (status <> 'cancelled');
create index on public.signups (player_id) where (status = 'confirmed');
create index on public.signups (session_id) where (status = 'confirmed');

-- -----------------------------------------------------------------------------
-- character_import: holding table for the existing spreadsheet
-- Columns mirror the sheet: Campaign | Character | Total Level | Species |
-- 1st Class Level | 1st Class | 1st Subclass | 2nd Class Level | 2nd Class |
-- 2nd Subclass | Status | Player (Discord name) | Name (display name)
-- Load it as an admin (e.g. CSV import in the Supabase dashboard). Rows are
-- attached to a profile when that player first logs in (see
-- attach_imported_characters) or by an admin with attach_import_row().
--
-- MATCHING CAVEAT: the only link between a sheet row and a login is the
-- Discord name. Discord usernames can be changed and later reused by someone
-- else, and display names are not unique at all. Matching is exact
-- (case-insensitive) on the Discord *username* only; anything else is left
-- pending for an admin to attach by hand.
-- -----------------------------------------------------------------------------
create table public.character_import (
  id                   uuid primary key default gen_random_uuid(),
  import_batch         text not null default to_char(now(), 'YYYY-MM-DD'),
  source_row           integer,                 -- row number in the sheet, for tracing
  campaign_name        text,
  character_name       text not null,
  total_level          smallint,
  species              text,
  class1_level         smallint,
  class1               text,
  subclass1            text,
  class2_level         smallint,
  class2               text,
  subclass2            text,
  participation_status text,                    -- e.g. 'Semi-Regular'; matched to participation_statuses.label
  discord_name         text,
  display_name         text,
  state                text not null default 'pending'
                       check (state in ('pending', 'attached', 'error', 'skipped')),
  message              text,                    -- error, or warnings on an attached row
  attached_profile_id  uuid references public.profiles (id) on delete set null,
  attached_character_id uuid references public.characters (id) on delete set null,
  attached_at          timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);
create index on public.character_import (lower(btrim(discord_name))) where (state = 'pending');

-- Attach one import row to one profile. Internal: no permission check, so it
-- is not executable by app users (see grants). Never raises: failures are
-- written to the row as state 'error'.
create function private.attach_import_row_internal(p_import_id uuid, p_profile_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  r          public.character_import;
  v_campaign uuid;
  v_char     uuid;
  v_status   uuid;
  v_existing uuid;
  v_lvl1     int;
  v_sum      int := 0;
  v_warn     text[] := '{}';
begin
  select * into r from public.character_import where id = p_import_id for update;
  if not found or r.state = 'attached' then
    return coalesce(r.state, 'not_found');
  end if;

  begin
    if nullif(btrim(r.campaign_name), '') is not null then
      select id into v_campaign from public.campaigns
      where lower(name) = lower(btrim(r.campaign_name));
      if not found then
        raise exception 'campaign "%" not found', r.campaign_name;
      end if;
    end if;

    insert into public.characters (owner_id, name, species, campaign_id)
    values (p_profile_id, btrim(r.character_name), nullif(btrim(r.species), ''), v_campaign)
    returning id into v_char;

    if nullif(btrim(r.class1), '') is not null then
      -- If the 1st class level is blank, assume total minus 2nd class level.
      v_lvl1 := coalesce(r.class1_level, r.total_level - coalesce(r.class2_level, 0));
      if r.class1_level is null then
        v_warn := array_append(v_warn, '1st class level blank; derived from total level');
      end if;
      insert into public.character_classes (character_id, position, class_name, subclass, class_level)
      values (v_char, 1, btrim(r.class1), nullif(btrim(r.subclass1), ''), v_lvl1);
      v_sum := v_lvl1;
    end if;

    if nullif(btrim(r.class2), '') is not null then
      if r.class2_level is null then
        raise exception '2nd class given without a level';
      end if;
      insert into public.character_classes (character_id, position, class_name, subclass, class_level)
      values (v_char, 2, btrim(r.class2), nullif(btrim(r.subclass2), ''), r.class2_level);
      v_sum := v_sum + r.class2_level;
    end if;

    if r.total_level is not null and r.total_level <> v_sum then
      v_warn := array_append(v_warn, format('sheet total level %s but class levels sum to %s', r.total_level, v_sum));
    end if;

    if lower(btrim(r.participation_status)) = 'inactive' then
      -- Owner decision 2026-12-16: Inactive in the sheet applies to the character in that
      -- campaign, not the player's participation.
      update public.characters set active = false where id = v_char;
    elsif nullif(btrim(r.participation_status), '') is not null then
      select id into v_status from public.participation_statuses
      where lower(label) = lower(btrim(r.participation_status))
         or key = lower(btrim(r.participation_status));
      if not found then
        v_warn := array_append(v_warn, format('unknown status "%s" not recorded', r.participation_status));
      elsif v_campaign is null then
        v_warn := array_append(v_warn, 'status not recorded: no campaign');
      else
        select participation_status_id into v_existing from public.campaign_players
        where campaign_id = v_campaign and player_id = p_profile_id;
        if not found then
          insert into public.campaign_players (campaign_id, player_id, participation_status_id)
          values (v_campaign, p_profile_id, v_status);
        elsif v_existing <> v_status then
          -- Two sheet rows (two characters) disagree for the same player and campaign:
          -- keep the first, flag this one.
          v_warn := array_append(v_warn, 'status differs from an earlier row for this player and campaign; earlier value kept');
        end if;
      end if;
    end if;

    update public.character_import
    set state = 'attached', attached_profile_id = p_profile_id, attached_character_id = v_char,
        attached_at = now(),
        message = nullif(array_to_string(v_warn, '; '), '')
    where id = p_import_id;
    return 'attached';

  exception when others then
    -- Everything inside this block is rolled back; record why.
    update public.character_import
    set state = 'error', message = sqlerrm
    where id = p_import_id;
    return 'error';
  end;
end;
$$;

-- Called on first login (from handle_new_user). Matches pending rows by exact,
-- case-insensitive Discord username. Returns the number of rows attached.
create function private.attach_imported_characters(p_profile_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_id       uuid;
  n          int := 0;
begin
  select lower(btrim(discord_username)) into v_username
  from public.profiles where id = p_profile_id;
  if v_username is null or v_username = '' then
    return 0;
  end if;

  for v_id in
    select id from public.character_import
    where state = 'pending' and lower(btrim(discord_name)) = v_username
    order by source_row nulls last, created_at
  loop
    if private.attach_import_row_internal(v_id, p_profile_id) = 'attached' then
      n := n + 1;
    end if;
  end loop;
  return n;
end;
$$;

-- Admin: re-run matching for everyone who has already logged in (for rows
-- loaded after those players' first login). Returns rows attached.
create function public.attach_pending_imports()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  n    int := 0;
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  for v_id in
    select distinct p.id from public.profiles p
    join public.character_import i
      on i.state = 'pending' and lower(btrim(i.discord_name)) = lower(btrim(p.discord_username))
  loop
    n := n + private.attach_imported_characters(v_id);
  end loop;
  return n;
end;
$$;

-- Admin: attach (or retry) one row by hand, e.g. after fixing a typo or when
-- the Discord name didn't match. Reset state to 'pending' first to retry an error.
create function public.attach_import_row(p_import_id uuid, p_profile_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'NOT_ALLOWED';
  end if;
  return private.attach_import_row_internal(p_import_id, p_profile_id);
end;
$$;

-- -----------------------------------------------------------------------------
-- updated_at triggers
-- -----------------------------------------------------------------------------
create trigger set_updated_at before update on public.profiles       for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.venues         for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.game_tables    for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.campaigns      for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.campaign_staff for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.characters     for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.sessions       for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.signups        for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.campaign_types         for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.character_classes      for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.participation_statuses for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.campaign_players       for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.character_import       for each row execute function private.set_updated_at();

-- =============================================================================
-- Helper functions used by RLS policies
-- SECURITY DEFINER so they can read profiles/campaign_staff without tripping
-- RLS on those tables (avoids recursive policies).
-- =============================================================================
create function private.is_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role = 'admin'
  );
$$;

create function private.is_dm_or_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role in ('dm', 'admin')
  );
$$;

create function private.is_campaign_staff(p_campaign_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.campaign_staff
    where campaign_id = p_campaign_id and profile_id = (select auth.uid())
  );
$$;

-- Can the current user manage this session? Admin, campaign staff, or the
-- session's own (fill-in) DM.
create function private.can_manage_session(p_session_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_admin() or exists (
    select 1 from public.sessions s
    where s.id = p_session_id
      and (s.dm_id = (select auth.uid()) or private.is_campaign_staff(s.campaign_id))
  );
$$;

-- =============================================================================
-- Triggers with business rules
-- =============================================================================

-- Create the profile on first Discord login.
-- NOTE: the metadata keys below are what Supabase's Discord provider is
-- believed to populate. VERIFY against a real login on the dev project
-- (Authentication > Users > raw_user_meta_data) before relying on them.
-- Everything is coalesced so a missing key can never block account creation.
create function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
begin
  insert into public.profiles (id, display_name, discord_id, discord_username, email)
  values (
    new.id,
    left(coalesce(
      nullif(btrim(m -> 'custom_claims' ->> 'global_name'), ''),
      nullif(btrim(m ->> 'full_name'), ''),
      nullif(btrim(m ->> 'name'), ''),
      'Player'), 64),
    coalesce(m ->> 'provider_id', m ->> 'sub'),
    coalesce(m ->> 'full_name', m ->> 'name'),
    new.email
  );

  -- Attach spreadsheet-imported characters, if any match. Wrapped so that an
  -- import problem can never block someone from logging in.
  begin
    perform private.attach_imported_characters(new.id);
  exception when others then
    raise warning 'attach_imported_characters failed for %: %', new.id, sqlerrm;
  end;

  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

-- The creator of a campaign becomes its staff (DM) automatically.
create function private.add_campaign_creator_as_staff()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.created_by is not null then
    insert into public.campaign_staff (campaign_id, profile_id)
    values (new.id, new.created_by)
    on conflict do nothing;
  end if;
  return new;
end;
$$;

create trigger add_creator_as_staff
  after insert on public.campaigns
  for each row execute function private.add_campaign_creator_as_staff();

-- Force created_by to the real caller (can't impersonate another creator).
create function private.set_campaign_created_by()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if auth.uid() is not null then
    new.created_by := auth.uid();
  end if;
  return new;
end;
$$;

create trigger set_created_by
  before insert on public.campaigns
  for each row execute function private.set_campaign_created_by();

-- Session defaults: title from campaign name; open times from campaign
-- defaults, computed on the session's local date at the venue.
create function private.session_defaults()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  c  public.campaigns;
  tz text;
  local_date date;
begin
  select * into c from public.campaigns where id = new.campaign_id;
  select timezone into tz from public.venues where id = new.venue_id;

  if new.title is null or btrim(new.title) = '' then
    new.title := c.name;
  end if;

  local_date := (new.starts_at at time zone tz)::date;

  if new.priority_open_at is null and c.priority_open_days_before is not null then
    new.priority_open_at :=
      ((local_date - c.priority_open_days_before) + c.priority_open_time) at time zone tz;
  end if;

  if new.general_open_at is null and c.general_open_days_before is not null then
    new.general_open_at :=
      ((local_date - c.general_open_days_before) + c.general_open_time) at time zone tz;
  end if;

  -- A campaign default can land at or after the start (e.g. a 10:01 default for
  -- a morning game). Say so clearly instead of failing a check constraint.
  if new.general_open_at is not null and new.general_open_at >= new.starts_at then
    raise exception 'OPEN_TIME_AFTER_START'
      using detail = format('signups would open at %s, after the session starts at %s',
                            new.general_open_at, new.starts_at),
            hint = 'Set general_open_at (and priority_open_at) explicitly for this session.';
  end if;

  return new;
end;
$$;

create trigger session_defaults
  before insert on public.sessions
  for each row execute function private.session_defaults();

-- Phase 1: refuse to lower a cap below the current confirmed count.
-- (Phase 2 replaces this with "move latest signups to the waitlist".)
-- The UPDATE holds the session row lock, so this serialises with claim_seat().
create function private.check_seat_cap()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  n int;
begin
  if new.seat_cap < old.seat_cap then
    select count(*) into n from public.signups
    where session_id = new.id and status = 'confirmed';
    if n > new.seat_cap then
      raise exception 'CAP_BELOW_CONFIRMED'
        using detail = format('%s confirmed signups; cap %s is too low', n, new.seat_cap),
              errcode = 'P0001';
    end if;
  end if;
  return new;
end;
$$;

create trigger check_seat_cap
  before update of seat_cap on public.sessions
  for each row execute function private.check_seat_cap();

-- =============================================================================
-- Atomic seat claim
-- =============================================================================
-- Errors are raised with a stable code in the message, so the app can map
-- them to friendly text:
--   NOT_LOGGED_IN, SESSION_NOT_FOUND, SESSION_NOT_OPEN, SIGNUPS_NOT_OPEN_YET,
--   SESSION_STARTED, CHARACTER_INVALID, CHARACTER_BLOCKED, ALREADY_SIGNED_UP, OVERLAPPING_SEAT,
--   SESSION_FULL
--
-- Concurrency: locks the caller's profile row, then the session row, always in
-- that order (no deadlocks between two claims).
--   * the session lock serialises everyone claiming THIS session, so the count
--     check and the insert can't be split by another claim (last-seat race)
--   * the profile lock serialises THIS player's claims, so two simultaneous
--     claims for two overlapping sessions can't both pass the overlap check
create function public.claim_seat(
  p_session_id   uuid,
  p_character_id uuid,
  p_note_to_dm   text default null
)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_session   public.sessions;
  v_confirmed int;
  v_signup    public.signups;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  -- 1. Lock the player, then the session.
  perform 1 from public.profiles where id = v_uid for update;
  if not found then
    raise exception 'NOT_LOGGED_IN' using detail = 'no profile row';
  end if;

  select * into v_session from public.sessions where id = p_session_id for update;
  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  -- 2. Session is open for signups.
  if v_session.status <> 'published' then
    raise exception 'SESSION_NOT_OPEN';
  end if;
  if now() >= v_session.starts_at then
    raise exception 'SESSION_STARTED';
  end if;
  -- Phase 1 has no regulars, so only the general open time applies.
  -- Phase 2 adds: regulars may claim from priority_open_at.
  if v_session.general_open_at is not null and now() < v_session.general_open_at then
    raise exception 'SIGNUPS_NOT_OPEN_YET'
      using detail = v_session.general_open_at::text;
  end if;

  -- 3. Character belongs to the caller and is active.
  perform 1 from public.characters
  where id = p_character_id and owner_id = v_uid and active;
  if not found then
    raise exception 'CHARACTER_INVALID';
  end if;
  perform 1 from public.characters where id = p_character_id and dm_blocked;
  if found then
    raise exception 'CHARACTER_BLOCKED';
  end if;

  -- 4. Not already signed up (the partial unique index is the backstop).
  perform 1 from public.signups
  where session_id = p_session_id and player_id = v_uid and status <> 'cancelled';
  if found then
    raise exception 'ALREADY_SIGNED_UP';
  end if;

  -- 5. No confirmed seat in an overlapping, non-cancelled session.
  perform 1
  from public.signups su
  join public.sessions s on s.id = su.session_id
  where su.player_id = v_uid
    and su.status = 'confirmed'
    and s.status <> 'cancelled'
    and s.id <> p_session_id
    and tstzrange(s.starts_at, s.ends_at, '[)')
        && tstzrange(v_session.starts_at, v_session.ends_at, '[)');
  if found then
    raise exception 'OVERLAPPING_SEAT';
  end if;

  -- 6. Seat available.
  select count(*) into v_confirmed
  from public.signups
  where session_id = p_session_id and status = 'confirmed';
  if v_confirmed >= v_session.seat_cap then
    raise exception 'SESSION_FULL';
  end if;

  -- 7. Claim.
  insert into public.signups (session_id, player_id, character_id, status, note_to_dm, confirmed_at)
  values (p_session_id, v_uid, p_character_id, 'confirmed',
          nullif(btrim(p_note_to_dm), ''), now())
  returning * into v_signup;

  return v_signup;
end;
$$;

-- Cancel your own signup. Locks the session too, so phase 2 can offer the
-- freed seat in the same transaction.
create function public.cancel_signup(p_signup_id uuid)
returns public.signups
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := auth.uid();
  v_signup public.signups;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;

  select * into v_signup from public.signups
  where id = p_signup_id and player_id = v_uid;
  if not found then
    raise exception 'SIGNUP_NOT_FOUND';
  end if;

  perform 1 from public.sessions where id = v_signup.session_id for update;

  update public.signups
  set status = 'cancelled', cancelled_at = now()
  where id = p_signup_id and status <> 'cancelled'
  returning * into v_signup;

  if not found then
    raise exception 'ALREADY_CANCELLED';
  end if;

  return v_signup;
end;
$$;

-- =============================================================================
-- Public read-only views (board and roster, visible without login)
-- These run with the view owner's rights (deliberately NOT security_invoker),
-- so they bypass RLS on the base tables. That is why they expose only fixed,
-- non-sensitive columns and filter out drafts and cancelled signups.
-- Supabase's linter will flag them as "security definer view"; that is expected.
-- =============================================================================
create view public.session_board as
select
  s.id,
  s.campaign_id,
  c.name            as campaign_name,
  ct.key            as campaign_type,
  ct.label          as campaign_type_label,
  s.title,
  s.starts_at,
  s.ends_at,
  v.name            as venue_name,
  v.timezone        as venue_timezone,
  t.name            as table_name,
  dm.display_name   as dm_name,
  s.min_level,
  s.max_level,
  s.description,
  s.status,
  s.seat_cap,
  coalesce(cnt.confirmed, 0)                         as seats_taken,
  greatest(s.seat_cap - coalesce(cnt.confirmed, 0), 0) as seats_left,
  s.priority_open_at,
  s.general_open_at,
  s.recap
from public.sessions s
join public.campaigns   c on c.id = s.campaign_id
join public.campaign_types ct on ct.id = c.type_id
join public.venues      v on v.id = s.venue_id
join public.game_tables t on t.id = s.table_id
left join public.profiles dm on dm.id = s.dm_id
left join lateral (
  select count(*)::int as confirmed
  from public.signups su
  where su.session_id = s.id and su.status = 'confirmed'
) cnt on true
where s.status <> 'draft';

create view public.session_roster as
select
  su.session_id,
  su.id             as signup_id,
  su.status,
  p.display_name    as player_name,
  ch.name           as character_name,
  ch.species,
  (select sum(x.class_level)::int from public.character_classes x
    where x.character_id = ch.id)                         as total_level,
  (select string_agg(x.class_name || ' ' || x.class_level
                     || coalesce(' (' || x.subclass || ')', ''), ' / ' order by x.position)
     from public.character_classes x where x.character_id = ch.id) as classes,
  su.created_at
from public.signups su
join public.sessions   s  on s.id = su.session_id
join public.profiles   p  on p.id = su.player_id
join public.characters ch on ch.id = su.character_id
where s.status <> 'draft'
  and su.status in ('confirmed', 'waitlist');

-- Other published sessions that overlap a given session and still have seats
-- (for the "this one is full, try..." message).
create function public.open_overlapping_sessions(p_session_id uuid)
returns setof public.session_board
language sql stable
set search_path = ''
as $$
  select b.*
  from public.session_board b
  join public.sessions target on target.id = p_session_id
  where b.id <> target.id
    and b.status = 'published'
    and b.seats_left > 0
    and b.starts_at > now()
    and tstzrange(b.starts_at, b.ends_at, '[)')
        && tstzrange(target.starts_at, target.ends_at, '[)')
  order by b.starts_at;
$$;

-- =============================================================================
-- Row-level security and privileges
-- Supabase grants anon/authenticated broad rights on new public objects by
-- default, so every table starts by revoking those and granting back only
-- what is needed. RLS then filters rows.
-- =============================================================================
alter table public.profiles       enable row level security;
alter table public.venues         enable row level security;
alter table public.game_tables    enable row level security;
alter table public.campaigns      enable row level security;
alter table public.campaign_staff enable row level security;
alter table public.characters     enable row level security;
alter table public.sessions       enable row level security;
alter table public.signups        enable row level security;
alter table public.campaign_types         enable row level security;
alter table public.character_classes      enable row level security;
alter table public.participation_statuses enable row level security;
alter table public.campaign_players       enable row level security;
alter table public.character_import       enable row level security;

revoke all on public.profiles, public.venues, public.game_tables, public.campaigns,
              public.campaign_staff, public.characters, public.sessions, public.signups
  from anon, authenticated;
revoke all on public.campaign_types, public.character_classes, public.participation_statuses,
              public.campaign_players, public.character_import
  from anon, authenticated;
revoke all on public.session_board, public.session_roster, public.character_summary from anon, authenticated;

-- ---- profiles: private. Others' names reach the public only via the views.
grant select on public.profiles to authenticated;
grant update (display_name, notification_pref) on public.profiles to authenticated;
-- role, discord_*, email: not updatable by users. Admins change roles in the
-- Supabase dashboard for now (service role bypasses RLS).

create policy "profiles: read own, admins read all"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or private.is_admin());

create policy "profiles: update own"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- ---- venues, game_tables: public read, admin write
grant select on public.venues, public.game_tables to anon, authenticated;
grant insert, update, delete on public.venues, public.game_tables to authenticated;

create policy "venues: public read"  on public.venues for select to anon, authenticated using (true);
create policy "venues: admin insert" on public.venues for insert to authenticated with check (private.is_admin());
create policy "venues: admin update" on public.venues for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy "venues: admin delete" on public.venues for delete to authenticated using (private.is_admin());

create policy "tables: public read"  on public.game_tables for select to anon, authenticated using (true);
create policy "tables: admin insert" on public.game_tables for insert to authenticated with check (private.is_admin());
create policy "tables: admin update" on public.game_tables for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy "tables: admin delete" on public.game_tables for delete to authenticated using (private.is_admin());

-- ---- campaigns: public read; DMs/admins create; staff/admins edit; admins delete
grant select on public.campaigns to anon, authenticated;
grant insert, update, delete on public.campaigns to authenticated;

create policy "campaigns: public read" on public.campaigns for select to anon, authenticated using (true);
create policy "campaigns: dm or admin create" on public.campaigns for insert to authenticated
  with check (private.is_dm_or_admin());
create policy "campaigns: staff or admin update" on public.campaigns for update to authenticated
  using (private.is_admin() or private.is_campaign_staff(id))
  with check (private.is_admin() or private.is_campaign_staff(id));
create policy "campaigns: admin delete" on public.campaigns for delete to authenticated
  using (private.is_admin());

-- ---- campaign_staff: public read (DM names); admin manages (creator row is added by trigger)
grant select on public.campaign_staff to anon, authenticated;
grant insert, delete on public.campaign_staff to authenticated;

create policy "staff: public read"  on public.campaign_staff for select to anon, authenticated using (true);
create policy "staff: admin insert" on public.campaign_staff for insert to authenticated with check (private.is_admin());
create policy "staff: admin delete" on public.campaign_staff for delete to authenticated using (private.is_admin());

-- ---- characters: owner reads and edits; no delete for anyone but service role.
-- Public sees character names only through session_roster.
grant select on public.characters to authenticated;
grant insert (name, species, campaign_id, active) on public.characters to authenticated;
grant update (name, species, campaign_id, active) on public.characters to authenticated;

create policy "characters: owner, campaign DM or admin read" on public.characters for select to authenticated
  using (owner_id = (select auth.uid()) or private.is_admin()
         or (campaign_id is not null and private.is_campaign_staff(campaign_id)));
-- owner_id defaults to the caller (column default below), and the check pins it.
create policy "characters: owner insert" on public.characters for insert to authenticated
  with check (owner_id = (select auth.uid()));
create policy "characters: owner update" on public.characters for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

alter table public.characters alter column owner_id set default auth.uid();

-- ---- sessions: public reads non-draft; managers read drafts; staff/admin write
grant select on public.sessions to anon, authenticated;
grant insert, delete on public.sessions to authenticated;
-- campaign_id is deliberately not updatable from the app (prevents a fill-in DM
-- moving a session into a campaign they don't run).
grant update (title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, min_level, max_level,
              description, status, priority_open_at, general_open_at, recap)
  on public.sessions to authenticated;

create policy "sessions: public read published" on public.sessions for select to anon, authenticated
  using (status <> 'draft');
create policy "sessions: managers read drafts" on public.sessions for select to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or dm_id = (select auth.uid()));
create policy "sessions: staff or admin create" on public.sessions for insert to authenticated
  with check (private.is_admin() or private.is_campaign_staff(campaign_id));
create policy "sessions: managers update" on public.sessions for update to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id) or dm_id = (select auth.uid()))
  with check (private.is_admin() or private.is_campaign_staff(campaign_id) or dm_id = (select auth.uid()));
create policy "sessions: admin delete" on public.sessions for delete to authenticated
  using (private.is_admin());

-- ---- signups: no direct writes; read own, or the session's managers
grant select on public.signups to authenticated;

create policy "signups: own or session managers" on public.signups for select to authenticated
  using (player_id = (select auth.uid()) or private.can_manage_session(session_id));

-- ---- lookup tables: public read, admin write
grant select on public.campaign_types, public.participation_statuses to anon, authenticated;
grant insert, update, delete on public.campaign_types, public.participation_statuses to authenticated;

create policy "campaign_types: public read"  on public.campaign_types for select to anon, authenticated using (true);
create policy "campaign_types: admin insert" on public.campaign_types for insert to authenticated with check (private.is_admin());
create policy "campaign_types: admin update" on public.campaign_types for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy "campaign_types: admin delete" on public.campaign_types for delete to authenticated using (private.is_admin());

create policy "participation_statuses: public read"  on public.participation_statuses for select to anon, authenticated using (true);
create policy "participation_statuses: admin insert" on public.participation_statuses for insert to authenticated with check (private.is_admin());
create policy "participation_statuses: admin update" on public.participation_statuses for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy "participation_statuses: admin delete" on public.participation_statuses for delete to authenticated using (private.is_admin());

-- ---- character_classes: follow the owning character. Deleting a class row is
-- allowed (fixing mistakes); deleting the character itself is not.
grant select on public.character_classes to authenticated;
grant insert (character_id, position, class_name, subclass, class_level) on public.character_classes to authenticated;
grant update (position, class_name, subclass, class_level) on public.character_classes to authenticated;
grant delete on public.character_classes to authenticated;

create policy "character_classes: owner, campaign DM or admin read" on public.character_classes for select to authenticated
  using (private.is_admin() or exists (select 1 from public.characters c
         where c.id = character_id
           and (c.owner_id = (select auth.uid())
                or (c.campaign_id is not null and private.is_campaign_staff(c.campaign_id)))));
create policy "character_classes: owner insert" on public.character_classes for insert to authenticated
  with check (exists (select 1 from public.characters c
              where c.id = character_id and c.owner_id = (select auth.uid())));
create policy "character_classes: owner update" on public.character_classes for update to authenticated
  using (exists (select 1 from public.characters c
         where c.id = character_id and c.owner_id = (select auth.uid())))
  with check (exists (select 1 from public.characters c
              where c.id = character_id and c.owner_id = (select auth.uid())));
create policy "character_classes: owner delete" on public.character_classes for delete to authenticated
  using (exists (select 1 from public.characters c
         where c.id = character_id and c.owner_id = (select auth.uid())));

-- ---- campaign_players: NOT public (a label like 'Inactive' about a named person).
-- The player sees their own rows; campaign staff and admins see and set them.
grant select on public.campaign_players to authenticated;
grant insert (campaign_id, player_id, participation_status_id) on public.campaign_players to authenticated;
grant update (participation_status_id) on public.campaign_players to authenticated;
grant delete on public.campaign_players to authenticated;

create policy "campaign_players: own, staff or admin read" on public.campaign_players for select to authenticated
  using (player_id = (select auth.uid()) or private.is_admin() or private.is_campaign_staff(campaign_id));
create policy "campaign_players: staff or admin insert" on public.campaign_players for insert to authenticated
  with check (private.is_admin() or private.is_campaign_staff(campaign_id));
create policy "campaign_players: staff or admin update" on public.campaign_players for update to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id))
  with check (private.is_admin() or private.is_campaign_staff(campaign_id));
create policy "campaign_players: staff or admin delete" on public.campaign_players for delete to authenticated
  using (private.is_admin() or private.is_campaign_staff(campaign_id));

-- ---- character_import: admins only (contains Discord names)
grant select, insert, update, delete on public.character_import to authenticated;
create policy "character_import: admin only" on public.character_import for all to authenticated
  using (private.is_admin()) with check (private.is_admin());

-- ---- views
grant select on public.character_summary to authenticated;
grant select on public.session_board, public.session_roster to anon, authenticated;

-- ---- functions: Postgres grants EXECUTE to PUBLIC by default; tighten it.
revoke execute on function public.claim_seat(uuid, uuid, text)   from public, anon;
revoke execute on function public.cancel_signup(uuid)             from public, anon;
grant  execute on function public.claim_seat(uuid, uuid, text)   to authenticated;
grant  execute on function public.cancel_signup(uuid)             to authenticated;

revoke execute on function public.attach_import_row(uuid, uuid)          from public, anon;
grant  execute on function public.attach_import_row(uuid, uuid)          to authenticated;
revoke execute on function public.attach_pending_imports()                from public, anon;
grant  execute on function public.attach_pending_imports()                to authenticated;
revoke execute on function public.set_character_active(uuid, boolean)    from public, anon;
grant  execute on function public.set_character_active(uuid, boolean)    to authenticated;
revoke execute on function public.set_character_dm_block(uuid, boolean)  from public, anon;
grant  execute on function public.set_character_dm_block(uuid, boolean)  to authenticated;

-- private schema: nothing executable by app roles except the RLS helpers.
revoke execute on all functions in schema private from public, anon, authenticated;
grant  execute on function private.is_admin(), private.is_dm_or_admin(),
                           private.is_campaign_staff(uuid), private.can_manage_session(uuid)
  to anon, authenticated;

-- service_role (server-side code with the secret key; bypasses RLS). New
-- Supabase projects no longer grant it access to new public tables by default
-- (changelog 2026-04-28), so grant it explicitly. Never use it in the browser.
grant select, insert, update, delete on all tables in schema public to service_role;
grant execute on all functions in schema public to service_role;

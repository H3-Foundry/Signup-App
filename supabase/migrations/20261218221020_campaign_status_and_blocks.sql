-- =============================================================================
-- Campaign statuses, and DM blocks that stick (owner decisions 2026-12-18)
-- =============================================================================
-- 1. campaign_statuses: lookup table (like campaign_types), so a new status is
--    one INSERT by an admin. The app checks the allows_signups column, never
--    a status key. Every campaign gets a status; new ones default to 'active'.
-- 2. claim_seat(): a character can only take a seat in its own campaign's
--    sessions, and only while that campaign's status allows signups.
-- 3. A character's campaign is fixed once set. Players must pick one when they
--    create a character and can't change it later (so a blocked character
--    can't be moved out of its campaign). To play the same character in
--    another campaign, the player creates it there (same name is allowed).
-- 4. A player can't reactivate a DM-blocked character. The campaign's DMs and
--    admins still can. Players change "active" only through
--    set_character_active(), which enforces this.
-- =============================================================================

-- ---- 1. campaign_statuses ----------------------------------------------------
create table public.campaign_statuses (
  id             uuid primary key default gen_random_uuid(),
  key            text not null unique check (key ~ '^[a-z][a-z0-9_]*$'),  -- stable code
  label          text not null,                                           -- shown to people
  description    text,
  allows_signups boolean not null default false,
  sort_order     smallint not null default 0,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

insert into public.campaign_statuses (key, label, description, allows_signups, sort_order) values
  ('active',    'Active',    'Running; players can sign up.',                 true,  10),
  ('paused',    'Paused',    'On hold for now; expected to resume.',          false, 20),
  ('inactive',  'Inactive',  'Not running and not expected to resume soon.',  false, 30),
  ('completed', 'Completed', 'Finished.',                                     false, 40);

create trigger set_updated_at before update on public.campaign_statuses
  for each row execute function private.set_updated_at();

alter table public.campaign_statuses enable row level security;
grant select on public.campaign_statuses to anon, authenticated;
grant insert, update, delete on public.campaign_statuses to authenticated;
grant select, insert, update, delete on public.campaign_statuses to service_role;
create policy "campaign_statuses: public read"  on public.campaign_statuses for select to anon, authenticated using (true);
create policy "campaign_statuses: admin insert" on public.campaign_statuses for insert to authenticated with check (private.is_admin());
create policy "campaign_statuses: admin update" on public.campaign_statuses for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy "campaign_statuses: admin delete" on public.campaign_statuses for delete to authenticated using (private.is_admin());

-- Every campaign has a status. Existing campaigns become 'active'. A status
-- that campaigns still use can't be deleted (the foreign key refuses it).
-- Campaign DMs and admins change it through the existing campaigns update policy.
alter table public.campaigns add column status_id uuid references public.campaign_statuses (id);
update public.campaigns
  set status_id = (select id from public.campaign_statuses where key = 'active');
alter table public.campaigns alter column status_id set not null;
create index on public.campaigns (status_id);

-- New campaigns default to 'active' when no status is given.
create function private.set_campaign_default_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status_id is null then
    select id into new.status_id from public.campaign_statuses where key = 'active';
  end if;
  return new;
end;
$$;

create trigger set_default_status
  before insert on public.campaigns
  for each row execute function private.set_campaign_default_status();

-- ---- 3. character campaign is fixed; players must pick one ---------------------
revoke update (campaign_id) on public.characters from authenticated;

drop policy "characters: owner insert" on public.characters;
create policy "characters: owner insert" on public.characters for insert to authenticated
  with check (owner_id = (select auth.uid()) and campaign_id is not null);

-- ---- 4. "active" changes only through set_character_active() -----------------
revoke update (active) on public.characters from authenticated;

create or replace function public.set_character_active(p_character_id uuid, p_active boolean)
returns public.characters
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_char    public.characters;
  v_manager boolean;
begin
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  v_manager := private.is_admin()
               or (v_char.campaign_id is not null and private.is_campaign_staff(v_char.campaign_id));
  if not (v_manager or v_char.owner_id = auth.uid()) then
    raise exception 'NOT_ALLOWED';
  end if;
  -- The owner may deactivate a blocked character, but not reactivate it.
  if p_active and v_char.dm_blocked and not v_manager then
    raise exception 'CHARACTER_BLOCKED';
  end if;
  update public.characters set active = p_active where id = p_character_id
  returning * into v_char;
  return v_char;
end;
$$;

-- ---- 2. claim_seat(): own campaign only, campaign must allow signups ----------
-- Same function as in the phase 1 migration with step 3b added.
create or replace function public.claim_seat(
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

  -- 3b. (2026-12-18) The character must belong to this session's campaign,
  --     and the campaign's status must allow signups.
  perform 1 from public.characters
  where id = p_character_id and campaign_id = v_session.campaign_id;
  if not found then
    raise exception 'CHARACTER_WRONG_CAMPAIGN';
  end if;
  perform 1
  from public.campaigns c
  join public.campaign_statuses cs on cs.id = c.status_id
  where c.id = v_session.campaign_id and cs.allows_signups;
  if not found then
    raise exception 'CAMPAIGN_NOT_OPEN';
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

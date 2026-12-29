-- =============================================================================
-- Characters: move, copy, and no campaign yet (owner decisions, 2026-12-29)
--
--   * A player can add a character with no campaign. It can't sign up until
--     it has one: every signup already checks the character's campaign.
--   * A character can move to another campaign only while it has never signed
--     up or joined a waitlist; cancelled ones count too. The player, an admin
--     or a DM of its current campaign can move it. Only the player and admins
--     can put it back to no campaign.
--   * A blocked character can't move or be copied. A DM or admin unblocks it
--     first.
--   * The player can copy any other character of theirs, also a deactivated
--     one. The copy takes the species and classes, starts active, and has no
--     signups. After that the two are separate.
--   * New, moved and copied characters can only go to a campaign that takes
--     signups. The add form already offered only those; now the database
--     refuses the others too.
--   * When someone else moves the character, the player gets a Discord message.
--     Like "signup_removed" it has no off switch, and waits for the morning
--     unless the player allows messages at night.
--
-- Nothing here changes existing rows. Past rosters find the character by its
-- ID, and regulars are counted per player, so neither depends on a move.
--
-- Error codes: NOT_LOGGED_IN, CHARACTER_NOT_FOUND, NOT_ALLOWED,
--   CHARACTER_BLOCKED, SAME_CAMPAIGN, CHARACTER_HAS_SIGNUPS, CAMPAIGN_NOT_OPEN,
--   NAME_TAKEN, NAME_LENGTH
-- Needs 20261228235500_new_user_messages (home_timezone) and 20261229010000_bans.
-- =============================================================================

-- ---- 1. Which campaigns take new characters ------------------------------------------
create function private.campaign_takes_characters(p_campaign_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.campaigns c
    join public.campaign_statuses cs on cs.id = c.status_id
    where c.id = p_campaign_id and cs.allows_signups);
$$;

-- ---- 2. Adding: the campaign is optional, and must take signups ------------------------
-- Was: campaign_id is not null.
drop policy "characters: owner insert" on public.characters;
create policy "characters: owner insert" on public.characters for insert to authenticated
  with check (owner_id = (select auth.uid())
              and (campaign_id is null or private.campaign_takes_characters(campaign_id)));

-- ---- 3. Which characters can still move -------------------------------------------------
create function private.has_signups(p_character_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from public.signups where character_id = p_character_id);
$$;

-- For the profile page: the caller's own.
create function public.my_movable_characters()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select ch.id from public.characters ch
  where ch.owner_id = auth.uid() and not ch.dm_blocked and not private.has_signups(ch.id);
$$;

-- For the campaign's manage page: its DMs and admins; empty for anyone else.
-- Without a campaign: everyone's characters that have none, admins only.
create function public.list_movable_characters(p_campaign_id uuid)
returns table (id uuid, name text, player_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select ch.id, ch.name, p.display_name
  from public.characters ch
  join public.profiles p on p.id = ch.owner_id
  where ch.campaign_id is not distinct from p_campaign_id
    and (private.is_admin() or private.is_campaign_staff(p_campaign_id))
    and not ch.dm_blocked and not private.has_signups(ch.id)
  order by lower(ch.name), lower(p.display_name), ch.id;
$$;

-- ---- 4. Moving ------------------------------------------------------------------------------
-- p_campaign_id null = no campaign.
create function public.move_character(p_character_id uuid, p_campaign_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_char    public.characters;
  v_from    text;
  v_to      text;
  v_message uuid;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  -- The lock every signup takes, so one can't slip in halfway.
  perform 1 from public.profiles
  where id = (select owner_id from public.characters where id = p_character_id)
  for no key update;
  select * into v_char from public.characters where id = p_character_id for update;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;

  if not (v_char.owner_id = v_uid or private.is_admin()
          or (p_campaign_id is not null and v_char.campaign_id is not null
              and private.is_campaign_staff(v_char.campaign_id))) then
    raise exception 'NOT_ALLOWED';
  end if;
  if v_char.dm_blocked then
    raise exception 'CHARACTER_BLOCKED';
  end if;
  if v_char.campaign_id is not distinct from p_campaign_id then
    raise exception 'SAME_CAMPAIGN';
  end if;
  if private.has_signups(p_character_id) then
    raise exception 'CHARACTER_HAS_SIGNUPS';
  end if;
  if p_campaign_id is not null and not private.campaign_takes_characters(p_campaign_id) then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;

  begin
    update public.characters set campaign_id = p_campaign_id where id = p_character_id;
  exception when unique_violation then
    raise exception 'NAME_TAKEN';
  end;

  if v_char.owner_id <> v_uid then
    select name into v_from from public.campaigns where id = v_char.campaign_id;
    select name into v_to   from public.campaigns where id = p_campaign_id;
    v_message := private.queue_discord_message(v_char.owner_id, 'character_moved',
      'Your character **' || private.discord_plain(v_char.name) || '** was moved'
        || coalesce(' from ' || private.discord_plain(v_from), '')
        || coalesce(' to ' || private.discord_plain(v_to), ' and has no campaign for now') || '.',
      now() + interval '3 days');
    update public.discord_messages
    set next_attempt_at = private.waitlist_send_time(now(), now() + interval '3 days', private.home_timezone())
    where id = v_message
      and not (select waitlist_overnight from public.profiles where id = v_char.owner_id);
  end if;
end;
$$;

-- ---- 5. Copying -----------------------------------------------------------------------------
-- The page suggests "Copy 1 of <name>"; the player may change it.
create function public.copy_character(p_character_id uuid, p_campaign_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_char public.characters;
  v_name text := btrim(p_name);
  v_new  uuid;
begin
  if v_uid is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  -- Locked so that a block can't be set halfway. Someone else's character
  -- counts as not found, also for DMs and admins.
  select * into v_char from public.characters
  where id = p_character_id and owner_id = v_uid
  for share;
  if not found then
    raise exception 'CHARACTER_NOT_FOUND';
  end if;
  if v_char.dm_blocked then
    raise exception 'CHARACTER_BLOCKED';
  end if;
  if p_campaign_id is not null and not private.campaign_takes_characters(p_campaign_id) then
    raise exception 'CAMPAIGN_NOT_OPEN';
  end if;
  if v_name is null or length(v_name) not between 1 and 64 then
    raise exception 'NAME_LENGTH';
  end if;

  begin
    insert into public.characters (owner_id, name, species, campaign_id)
    values (v_uid, v_name, v_char.species, p_campaign_id)
    returning id into v_new;
  exception when unique_violation then
    raise exception 'NAME_TAKEN';
  end;
  insert into public.character_classes (character_id, position, class_name, subclass, class_level)
  select v_new, x.position, x.class_name, x.subclass, x.class_level
  from public.character_classes x
  where x.character_id = p_character_id;
  return v_new;
end;
$$;

-- ---- 6. Permissions --------------------------------------------------------------------------
revoke execute on function private.has_signups(uuid) from public, anon, authenticated;
revoke execute on function private.campaign_takes_characters(uuid) from public, anon;
grant  execute on function private.campaign_takes_characters(uuid) to authenticated;  -- the insert policy
revoke execute on function
  public.my_movable_characters(),
  public.list_movable_characters(uuid),
  public.move_character(uuid, uuid),
  public.copy_character(uuid, uuid, text)
  from public, anon;
grant execute on function
  public.my_movable_characters(),
  public.list_movable_characters(uuid),
  public.move_character(uuid, uuid),
  public.copy_character(uuid, uuid, text)
  to authenticated, service_role;

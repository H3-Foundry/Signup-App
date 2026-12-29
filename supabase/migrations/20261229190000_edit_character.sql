-- =============================================================================
-- Editing a character in one go (owner decisions, 2026-12-29)
--
--   * The player changes the name, species and classes in one form. All of it
--     is saved, or nothing is.
--   * Classes are optional. Each has a level and, if they like, a subclass.
--     The total level is their sum, at most 20.
--   * Only the player can edit, at any time: also after signing up, and when
--     the character is deactivated or blocked, as renaming already worked.
--   * No message, and no history of earlier levels.
--
-- The function runs with the caller's own rights (not security definer), so
-- row-level security still decides which character they can change.
-- It adds no rights: players could already change each of these on their own.
--
-- p_classes: a list in the order the classes were taken, for example
--   [{"class_name": "Fighter", "class_level": 3, "subclass": "Champion"},
--    {"class_name": "Rogue", "class_level": 2, "subclass": null}]
-- It replaces the character's classes; [] removes them all.
--
-- Error codes: NOT_LOGGED_IN, CHARACTER_NOT_FOUND, NAME_LENGTH, SPECIES_LENGTH,
--   NAME_TAKEN, CLASS_INVALID, CLASS_TWICE, TOTAL_LEVEL_OVER_20
-- =============================================================================
create function public.save_character(
  p_character_id uuid,
  p_name         text,
  p_species      text,
  p_classes      jsonb
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_name    text := btrim(p_name);
  v_species text := nullif(btrim(p_species), '');
begin
  if auth.uid() is null then
    raise exception 'NOT_LOGGED_IN';
  end if;
  if v_name is null or length(v_name) not between 1 and 64 then
    raise exception 'NAME_LENGTH';
  end if;
  if length(v_species) > 64 then
    raise exception 'SPECIES_LENGTH';
  end if;

  if p_classes is null or jsonb_typeof(p_classes) <> 'array' then
    raise exception 'CLASS_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_classes) x
    where length(btrim(coalesce(x ->> 'class_name', ''))) not between 1 and 40
       or length(btrim(x ->> 'subclass')) > 60
       or coalesce(x ->> 'class_level', '') !~ '^([1-9]|1[0-9]|20)$'
  ) then
    raise exception 'CLASS_INVALID';
  end if;
  if (select count(*) <> count(distinct lower(btrim(x ->> 'class_name')))
      from jsonb_array_elements(p_classes) x) then
    raise exception 'CLASS_TWICE';
  end if;
  if (select sum((x ->> 'class_level')::int) from jsonb_array_elements(p_classes) x) > 20 then
    raise exception 'TOTAL_LEVEL_OVER_20';
  end if;

  -- Someone else's character counts as not found, also for DMs and admins.
  begin
    update public.characters set name = v_name, species = v_species
    where id = p_character_id and owner_id = auth.uid();
    if not found then
      raise exception 'CHARACTER_NOT_FOUND';
    end if;
  exception when unique_violation then
    raise exception 'NAME_TAKEN';
  end;

  delete from public.character_classes where character_id = p_character_id;
  insert into public.character_classes (character_id, position, class_name, subclass, class_level)
  select p_character_id, x.n, btrim(x.c ->> 'class_name'),
         nullif(btrim(x.c ->> 'subclass'), ''), (x.c ->> 'class_level')::smallint
  from jsonb_array_elements(p_classes) with ordinality x(c, n);
end;
$$;

revoke execute on function public.save_character(uuid, text, text, jsonb) from public, anon;
grant  execute on function public.save_character(uuid, text, text, jsonb) to authenticated, service_role;

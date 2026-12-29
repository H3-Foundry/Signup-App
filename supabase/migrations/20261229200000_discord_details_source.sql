-- A new account's Discord details come only from a Discord login.
-- Needed before any second way to sign in is added (the planned backup email
-- login). For Discord logins, today's only way in, nothing changes.
--
-- raw_app_meta_data is written by Supabase itself: it sets "provider" when it
-- creates the account. An account created any other way starts with the name
-- "Player" and no Discord ID or username, so nothing is matched to it by
-- Discord name (imported characters, past attendance).
--
-- Existing accounts aren't touched. Changed from the phase 1 schema: only m.
create or replace function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  m jsonb := case when new.raw_app_meta_data ->> 'provider' = 'discord'
                  then coalesce(new.raw_user_meta_data, '{}'::jsonb)
                  else '{}'::jsonb end;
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

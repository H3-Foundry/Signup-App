-- =============================================================================
-- The Discord sender's address is a setting (owner decision, 2026-12-31)
--
-- The Edge Function that sends Discord messages is deployed under a long random
-- name, different in each project. Only the database needs to know it, so it is
-- a row and never part of the repo. BEFORE this migration, deploy the function
-- under that name and set the row:
--   insert into private.settings (key, value) values ('sender_name', '<name>');
-- Until that row exists nothing is sent; messages wait.
-- Needs 20261226240000.
-- =============================================================================

-- From 20261226240000. Changed: the function's name comes from the settings.
create or replace function private.kick_discord_sender()
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_url  text;
  v_name text;
begin
  -- Quiet minutes cost nothing: only call the function when something is due.
  if not exists (select 1 from public.discord_messages
                 where state in ('pending', 'sending') and next_attempt_at <= now())
     and not exists (select 1 from private.channel_posts
                     where not skipped and state <> 'failed' and next_attempt_at <= now()
                       and body is distinct from sent_body) then
    return;
  end if;
  select value into v_url  from private.settings where key = 'project_url';
  select value into v_name from private.settings where key = 'sender_name';
  if v_url is null or v_name is null then
    return;
  end if;
  perform net.http_post(
    url := v_url || '/functions/v1/' || v_name,
    body := '{}'::jsonb,
    timeout_milliseconds := 5000);
end;
$$;

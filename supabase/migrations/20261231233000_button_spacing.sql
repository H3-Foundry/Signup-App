-- =============================================================================
-- Space between the link and the buttons in Discord messages (owner request,
-- 2026-12-31): on a phone it was easy to open the link by accident.
--
-- A message with buttons now ends with an empty line and "Or just tap below:".
-- The line isn't stored, so it goes when the buttons go, and a message without
-- buttons doesn't get it. Changes no data. Needs 20261231230000.
-- =============================================================================

-- The buttons a message goes out with. Null if it has none, or while the owner
-- hasn't connected the buttons to Discord. (Was part of the function below.)
create function private.buttons_to_send(p_message_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select private.button_components(b.message_id, b.kind) from private.message_buttons b
  where b.message_id = p_message_id
    and exists (select 1 from private.settings where key = 'discord_buttons' and value = 'on');
$$;
revoke execute on function private.buttons_to_send(uuid) from public, anon, authenticated;

-- From 20261231230000. Changed: only the last statement, marked "New:".
create or replace function public.claim_discord_messages(p_limit integer default 10)
returns table (id uuid, discord_id text, body text, attempt smallint, components jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
begin
  -- Too late to be useful: never send an offer whose deadline has passed.
  update public.discord_messages m
  set state = 'expired'
  where m.state in ('pending', 'sending')
    and m.next_attempt_at <= now()
    and m.expires_at <= now();

  -- Out of tries (only reached when a sender died on the last one).
  update public.discord_messages m
  set state = 'failed', last_error = coalesce(m.last_error, 'no_result')
  where m.state = 'sending' and m.next_attempt_at <= now() and m.attempts >= 5;

  -- Nobody to send it to.
  update public.discord_messages m
  set state = 'failed', last_error = 'no_discord_id'
  from public.profiles p
  where p.id = m.profile_id and p.discord_id is null
    and m.state in ('pending', 'sending') and m.next_attempt_at <= now();

  -- A message about a changed game may have waited all night. Write it
  -- again, to fit the seats the player has now. A failure here must not stop
  -- the other messages, so then it goes out as it was.
  for r in
    select m.id, n.signup_id
    from public.discord_messages m
    join private.schedule_notices n on n.message_id = m.id
    where m.state in ('pending', 'sending') and m.next_attempt_at <= now()
      and m.kind in ('session_moved', 'session_restored')
    for update of m skip locked
  loop
    begin
      update public.discord_messages m
      set body = coalesce(private.schedule_message_body(r.signup_id), m.body)
      where m.id = r.id;
    exception when others then
      raise warning 'Could not refresh message %: %', r.id, sqlerrm;
    end;
  end loop;

  return query
  with due as (
    select m.id
    from public.discord_messages m
    where m.state in ('pending', 'sending') and m.next_attempt_at <= now()
    order by m.next_attempt_at, m.created_at
    limit greatest(1, least(p_limit, 50))
    for update skip locked
  )
  update public.discord_messages m
  set state = 'sending',
      attempts = m.attempts + 1,
      next_attempt_at = now() + interval '5 minutes'
  from due, public.profiles p
  where m.id = due.id and p.id = m.profile_id
  returning m.id, p.discord_id,
    -- New: the extra line, only in a message that goes out with buttons.
    m.body || case when private.buttons_to_send(m.id) is null then '' else E'\n\nOr just tap below:' end,
    m.attempts, private.buttons_to_send(m.id);
end;
$$;

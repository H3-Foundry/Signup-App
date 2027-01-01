-- "You can turn these messages off on your profile." at the very bottom of a
-- Discord message, below any buttons, with a gap above it (owner decision,
-- 2027-01-01).
--
-- The messages are still stored as before. Only how they go out changes, so
-- the functions that write them don't.
--
-- Deploy the new versions of both Edge Functions BEFORE this: an older sender
-- can't send text below the buttons, and Discord would refuse the message.

-- New: the message without its last line, if that is the "turn off" line.
create function private.body_above_buttons(p_body text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(p_body, E'\n+You can turn these messages off on your profile\\.$', '');
$$;

-- New: the gap and the line, in Discord's own format. Nothing for a message
-- that doesn't have the line.
create function private.below_buttons(p_body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select case when private.body_above_buttons(p_body) = p_body then '[]'::jsonb
    else jsonb_build_array(
      jsonb_build_object('type', 14, 'divider', false, 'spacing', 1),
      jsonb_build_object('type', 10, 'content', 'You can turn these messages off on your profile.')) end;
$$;

-- New: a message without buttons, with a blank line above the line.
create function private.spaced_body(p_body text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when private.body_above_buttons(p_body) = p_body then p_body
    else private.body_above_buttons(p_body)
         || E'\n\nYou can turn these messages off on your profile.' end;
$$;

revoke execute on function
  private.body_above_buttons(text),
  private.below_buttons(text),
  private.spaced_body(text)
from public, anon, authenticated;

-- From 20270101180000. Changed: the part marked "New".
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
    -- New: with buttons, the "turn off" line goes below them instead.
    case when private.buttons_to_send(m.id) is null then private.spaced_body(m.body)
      else private.body_above_buttons(m.body) || private.tap_line(m.id) end,
    m.attempts,
    private.buttons_to_send(m.id) || private.below_buttons(m.body);
end;
$$;

-- From 20261231230000. Changed: a message whose buttons are taken off without an
-- answer gets the blank line too.
create or replace function public.claim_button_removals(p_limit integer default 10)
returns table (id uuid, channel_id text, discord_message_id text, body text, attempt smallint)
language sql
security definer
set search_path = ''
as $$
  with due as (
    select b.message_id
    from private.message_buttons b
    where b.message_id in (select r.message_id from private.buttons_to_remove() r)
    order by b.next_attempt_at
    limit greatest(1, least(p_limit, 50))
    for update skip locked
  )
  update private.message_buttons b
  set attempts = b.attempts + 1, next_attempt_at = now() + interval '5 minutes'
  from due, public.discord_messages m
  where b.message_id = due.message_id and m.id = b.message_id
  returning b.message_id, b.channel_id, b.discord_message_id, coalesce(b.final_body, private.spaced_body(m.body)), b.attempts;
$$;

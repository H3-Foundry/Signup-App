-- =============================================================================
-- "Sign up as ..." buttons: other characters (owner decisions, 2027-01-01)
--
--   * More than 5 characters: 5 buttons, for the ones they signed up with last
--     (then by name). Until now these players got no buttons, only the link.
--   * Every message with these buttons, however many, now ends with:
--       "Or just tap below. To sign up with a different character, use the link
--        above."
--     Waitlist messages keep "Or just tap below:".
--
-- Functions only; no data changes. Needs 20270101170000.
-- =============================================================================

-- New: the characters that can sign up through a message, in button order.
create function private.button_characters(p_message_id uuid)
returns table (id uuid, name text, place bigint)
language sql
stable
set search_path = ''
as $$
  select ch.id, ch.name,
    row_number() over (order by (select max(g.created_at) from public.signups g
                                 where g.character_id = ch.id) desc nulls last, ch.name, ch.id)
  from private.message_buttons b
  join public.discord_messages m on m.id = b.message_id
  join public.sessions s on s.id = b.session_id
  join public.characters ch on ch.owner_id = m.profile_id and ch.campaign_id = s.campaign_id
    and ch.active and not ch.dm_blocked
  where b.message_id = p_message_id;
$$;

-- From 20261231235500. Changed: 5 buttons at most, instead of none above 5.
create or replace function private.signup_buttons(p_message_id uuid, p_waitlist boolean)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case when count(*) > 0 then
    jsonb_build_array(jsonb_build_object('type', 1, 'components',
      jsonb_agg(jsonb_build_object('type', 2, 'style', 3,
        'label', case when p_waitlist then 'Join the waitlist as ' else 'Sign up as ' end
                 || case when length(ch.name) > 50 then left(ch.name, 49) || '…' else ch.name end,
        'custom_id', case when p_waitlist then 'wait:' else 'signup:' end || p_message_id || ':' || ch.id)
        order by ch.place)))
  end
  from private.button_characters(p_message_id) ch
  where ch.place <= 5;
$$;

-- New: the line above the buttons.
create function private.tap_line(p_message_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select case when exists (select 1 from private.message_buttons b
                           where b.message_id = p_message_id and b.kind = 'signup')
    then E'\n\nOr just tap below. To sign up with a different character, use the link above.'
    else E'\n\nOr just tap below:' end;
$$;

revoke execute on function private.button_characters(uuid), private.tap_line(uuid)
from public, anon, authenticated;

-- From 20261231233000. Changed: the last line comes from tap_line().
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
    m.body || case when private.buttons_to_send(m.id) is null then '' else private.tap_line(m.id) end,
    m.attempts, private.buttons_to_send(m.id);
end;
$$;

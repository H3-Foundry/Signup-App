-- Two changes to the messages for regulars (owner decisions, 2026-12-26):
--   * no reminder for a regular who already cancelled for that session.
--     Leaving its waitlist counts as cancelling too;
--   * clearer wording in the first message.
--
-- Only private.send_signup_messages() changes. create or replace keeps its
-- permissions. Needs 20261226210000_signup_messages.
create or replace function private.send_signup_messages()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  x        record;
  p        record;
  v_round  private.signup_notice_rounds;
  v_open   boolean;   -- open to everyone
  v_kind   text;
  v_free   int;
  v_title  text;
  v_body   text;
  v_id     uuid;
begin
  -- One run at a time; the next minute picks up whatever this one misses.
  if not pg_try_advisory_xact_lock(hashtext('private.send_signup_messages')) then
    return;
  end if;

  -- Waiting for the morning, but no longer true: they signed up or joined the
  -- waitlist, or the session was cancelled or moved to another date.
  update public.discord_messages m set state = 'expired'
  from private.signup_notices n
  join public.sessions s on s.id = n.session_id
  join public.venues   v on v.id = s.venue_id
  where m.id = n.message_id and m.state = 'pending' and m.attempts = 0
    and (s.status <> 'published'
         or (s.starts_at at time zone v.timezone)::date <> n.game_date
         or exists (select 1 from public.signups su
                    where su.session_id = s.id and su.player_id = n.profile_id
                      and su.status in ('confirmed', 'waitlist')));

  for x in
    select s.id, v.timezone as tz, (s.starts_at at time zone v.timezone)::date as game_date
    from public.sessions s
    join public.venues v on v.id = s.venue_id
    join public.campaigns c on c.id = s.campaign_id
    join public.campaign_statuses cs on cs.id = c.status_id
    where s.status = 'published' and s.starts_at > now() and cs.allows_signups
      and s.priority_open_at < s.general_open_at   -- false if either is null
      and s.priority_open_at <= now()
      and not exists (select 1 from private.signup_notice_rounds r
                      where r.session_id = s.id and r.done
                        and r.game_date = (s.starts_at at time zone v.timezone)::date)
  loop
    declare
      s public.sessions;
    begin
      select * into strict s from public.sessions where id = x.id;
      select * into v_round from private.signup_notice_rounds
      where session_id = s.id and game_date = x.game_date;

      v_open := now() >= s.general_open_at;
      -- Published only after it was open to everyone: one message, the first.
      v_kind := case when v_open and v_round.session_id is not null
                     then 'signup_reminder' else 'signup_opening' end;

      insert into private.signup_notice_rounds (session_id, game_date, done)
      values (s.id, x.game_date, v_open)
      on conflict (session_id, game_date) do update set done = excluded.done;

      v_free := s.seat_cap
        - (select count(*) from public.signups where session_id = s.id and status = 'confirmed')
        - (select count(*) from public.waitlist_offers where session_id = s.id and outcome = 'open');
      v_title := '"' || s.title || '" ('
              || to_char(s.starts_at at time zone x.tz, 'FMDy, Mon FMDD, FMHH12:MI AM') || ')';

      v_body := case
        when v_kind = 'signup_reminder' and v_free > 0 then
          'Reminder: you haven''t signed up for ' || v_title || E'.\n'
          || 'Signup is now open to everyone, and '
          || case when v_free = 1 then '1 seat is' else v_free || ' seats are' end || E' left.\n'
        when v_kind = 'signup_reminder' then
          'Reminder: you haven''t signed up for ' || v_title || E'.\n'
          || E'The table is full, but you can join the waitlist in case a seat opens.\n'
        else
          'Signup is open for ' || v_title || E'.\n'
          || case
               when v_open then ''
               when v_free > 0 then E'You''re a regular, so you can sign up now, before everyone else!\n'
               else E'The table is already full, but you''re a regular, so you can join the waitlist now, before everyone else!\n'
             end
          || case when v_open then ''
             else 'Signup opens for everyone else '
                  || to_char(s.general_open_at at time zone x.tz, 'FMDy, Mon FMDD "at" FMHH12:MI AM')
                  || E'.\n' end
          || case when v_free > 0 then E'No seat is held for you, so sign up to get one.\n'
             when v_open then E'The table is already full, but you can join the waitlist.\n'
             else '' end
        end
        || private.session_link(s.id, case when v_free > 0 then 'Sign up' else 'Join the waitlist' end)
        || E'\nYou can turn these messages off on your profile.';

      for p in
        select pr.id
        from public.profiles pr
        where pr.notify_openings
          and not exists (select 1 from private.signup_notices n
                          where n.session_id = s.id and n.game_date = x.game_date
                            and n.profile_id = pr.id and n.kind = v_kind)
          and not exists (select 1 from public.signups su
                          where su.session_id = s.id and su.player_id = pr.id
                            and su.status in ('confirmed', 'waitlist'))
          -- not whoever runs it
          and pr.id is distinct from s.dm_id
          and not (s.dm_id is null and exists (
                select 1 from public.campaign_staff st
                where st.campaign_id = s.campaign_id and st.profile_id = pr.id))
          and (v_kind = 'signup_opening' or private.clashing_seat(pr.id, s) is null)
          -- no reminder for someone who gave up a seat or a place in line here
          and (v_kind = 'signup_opening' or not exists (
                select 1 from public.signups su
                where su.session_id = s.id and su.player_id = pr.id and su.status = 'cancelled'))
          and (select r.is_regular from private.regular_status(s.id, pr.id) r)
      loop
        -- The first message is still waiting for the morning: this one replaces it.
        if v_kind = 'signup_reminder' then
          update public.discord_messages m set state = 'expired'
          from private.signup_notices n
          where n.session_id = s.id and n.game_date = x.game_date and n.profile_id = p.id
            and n.kind = 'signup_opening' and m.id = n.message_id and m.state = 'pending';
        end if;
        v_id := private.queue_discord_message(p.id, v_kind, v_body, s.starts_at);
        update public.discord_messages
        set next_attempt_at = private.waitlist_send_time(now(), s.starts_at, x.tz)
        where id = v_id;
        insert into private.signup_notices (session_id, profile_id, game_date, kind, message_id)
        values (s.id, p.id, x.game_date, v_kind, v_id);
      end loop;
    end;
  end loop;
end;
$$;

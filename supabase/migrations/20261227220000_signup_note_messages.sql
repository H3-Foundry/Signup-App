-- =============================================================================
-- Messages: DMs and admins read the notes players leave when they sign up
-- =============================================================================
-- Until now a note was saved on the signup (signups.note_to_dm) and shown
-- nowhere. Owner decisions, 2026-12-27:
--   - Readers: admins, the campaign's DMs, and the session's own (fill-in) DM.
--     That is private.can_manage_session(), the same rule as for signups.
--   - Notes stay listed when the player is on the waitlist or has cancelled.
--   - Archiving is personal: it never changes what another DM or admin sees.
--   - Read-only: nobody can reply here yet.
--
-- What this adds:
--   1. signup_notes: one row per note sent, copied by a trigger. A player who
--      moves from the waitlist to a seat can write a second note, which
--      replaces the one on the signup; here both are kept, each with its date.
--      Notes that already exist are copied too.
--   2. signup_note_status: per reader, when they read and archived a note.
--      No row = unread and not archived.
--   3. Functions for the page and the number on its tab: list_signup_notes(),
--      count_signup_notes(), mark_signup_notes_read(), archive_signup_note().
--
-- What it does NOT change: signing up, switching, the waitlist, and any
-- existing table or function.
--
-- Error code used: NOTE_NOT_FOUND (also for a note the caller may not read).
-- =============================================================================

-- ---- 1. The notes ---------------------------------------------------------------
create table public.signup_notes (
  id        uuid primary key default gen_random_uuid(),
  signup_id uuid not null references public.signups (id) on delete cascade,
  body      text not null check (length(body) between 1 and 1000),  -- same limit as signups.note_to_dm
  sent_at   timestamptz not null default now()
);
create index on public.signup_notes (signup_id);

create function private.log_signup_note()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  insert into public.signup_notes (signup_id, body) values (new.id, new.note_to_dm);
  return null;
end;
$$;
revoke execute on function private.log_signup_note() from public, anon, authenticated;

create trigger log_note_insert after insert on public.signups
  for each row when (new.note_to_dm <> '')
  execute function private.log_signup_note();
create trigger log_note_update after update of note_to_dm on public.signups
  for each row when (new.note_to_dm <> '' and new.note_to_dm is distinct from old.note_to_dm)
  execute function private.log_signup_note();

-- Existing notes. When a note was replaced before today only the last one is
-- left, and its date is when the player first signed up or joined the waitlist.
insert into public.signup_notes (signup_id, body, sent_at)
select id, note_to_dm, created_at from public.signups where note_to_dm <> '';

-- ---- 2. Read and archived, per reader --------------------------------------------
create table public.signup_note_status (
  note_id     uuid not null references public.signup_notes (id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  read_at     timestamptz not null default now(),
  archived_at timestamptz,
  primary key (note_id, profile_id)
);
create index on public.signup_note_status (profile_id);

-- No direct access and no policies: everything goes through the functions below.
alter table public.signup_notes       enable row level security;
alter table public.signup_note_status enable row level security;
revoke all on public.signup_notes, public.signup_note_status from public, anon, authenticated;
grant select, insert, update, delete on public.signup_notes, public.signup_note_status to service_role;

-- ---- 3. Functions -----------------------------------------------------------------
-- The sessions with notes that the caller manages. Checked once per session
-- instead of once per note, because the tab's number is read on every page.
create function private.sessions_with_my_notes()
returns setof uuid
language sql stable security definer
set search_path = ''
as $$
  select x.session_id
  from (select distinct su.session_id
        from public.signup_notes n join public.signups su on su.id = n.signup_id) x
  where private.can_manage_session(x.session_id);
$$;
revoke execute on function private.sessions_with_my_notes() from public, anon, authenticated;

-- Newest first. Players get no rows.
create function public.list_signup_notes(p_archived boolean default false)
returns table (id uuid, body text, sent_at timestamptz, unread boolean,
               player_name text, character_name text, campaign_name text,
               session_id uuid, session_title text, starts_at timestamptz,
               venue_timezone text, signup_status public.signup_status)
language sql stable security definer
set search_path = ''
as $$
  select n.id, n.body, n.sent_at, st.note_id is null,
         p.display_name, ch.name, c.name,
         s.id, s.title, s.starts_at, v.timezone, su.status
  from public.signup_notes n
  join public.signups    su on su.id = n.signup_id
  join public.sessions   s  on s.id  = su.session_id
  join public.campaigns  c  on c.id  = s.campaign_id
  join public.venues     v  on v.id  = s.venue_id
  join public.profiles   p  on p.id  = su.player_id
  join public.characters ch on ch.id = su.character_id
  left join public.signup_note_status st
    on st.note_id = n.id and st.profile_id = (select auth.uid())
  where su.session_id in (select private.sessions_with_my_notes())
    and (st.archived_at is not null) = coalesce(p_archived, false)
  order by n.sent_at desc, n.id;
$$;

-- For the tab: notes not archived, and how many of those are unread.
create function public.count_signup_notes()
returns table (total int, unread int)
language sql stable security definer
set search_path = ''
as $$
  select count(*)::int, (count(*) filter (where st.note_id is null))::int
  from public.signup_notes n
  join public.signups su on su.id = n.signup_id
  left join public.signup_note_status st
    on st.note_id = n.id and st.profile_id = (select auth.uid())
  where su.session_id in (select private.sessions_with_my_notes())
    and st.archived_at is null;
$$;

-- Ids the caller may not read are skipped.
create function public.mark_signup_notes_read(p_note_ids uuid[])
returns void
language sql security definer
set search_path = ''
as $$
  insert into public.signup_note_status (note_id, profile_id)
  select n.id, (select auth.uid())
  from public.signup_notes n
  join public.signups su on su.id = n.signup_id
  where n.id = any (p_note_ids)
    and private.can_manage_session(su.session_id)
  on conflict (note_id, profile_id) do nothing;
$$;

-- true = archive, false = move back. Either way the note counts as read.
create function public.archive_signup_note(p_note_id uuid, p_archived boolean)
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.signup_notes n
    join public.signups su on su.id = n.signup_id
    where n.id = p_note_id and private.can_manage_session(su.session_id)
  ) then
    raise exception 'NOTE_NOT_FOUND';
  end if;

  insert into public.signup_note_status (note_id, profile_id, archived_at)
  values (p_note_id, (select auth.uid()), case when p_archived then now() end)
  on conflict (note_id, profile_id) do update set archived_at = excluded.archived_at;
end;
$$;

revoke execute on function public.list_signup_notes(boolean)           from public, anon;
revoke execute on function public.count_signup_notes()                 from public, anon;
revoke execute on function public.mark_signup_notes_read(uuid[])       from public, anon;
revoke execute on function public.archive_signup_note(uuid, boolean)   from public, anon;
grant  execute on function public.list_signup_notes(boolean)           to authenticated, service_role;
grant  execute on function public.count_signup_notes()                 to authenticated, service_role;
grant  execute on function public.mark_signup_notes_read(uuid[])       to authenticated, service_role;
grant  execute on function public.archive_signup_note(uuid, boolean)   to authenticated, service_role;

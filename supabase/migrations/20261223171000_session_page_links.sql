-- Links in waitlist messages open the page for that one session
-- (/sessions/<id>) instead of its card on the full board (/#s-<id>).
--
-- Order: the site that private.settings 'site_url' points to must already have
-- that page, or the links lead nowhere. Messages already sent keep the old
-- link, which still works.
--
-- create or replace keeps the function's existing permissions.
create or replace function private.session_link(p_session_id uuid, p_action text)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select p_action || ' here: <' || rtrim(value, '/') || '/sessions/' || p_session_id || '>'
     from private.settings where key = 'site_url'),
    p_action || ' in the signup app.');
$$;

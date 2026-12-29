// A past session as its DM sees it after leaving the campaign: everything to
// look back on, nothing to change.
import type { SupabaseClient } from "@supabase/supabase-js";
import { formatSessionTime } from "@/lib/board/format";
import { loadNotes } from "@/lib/manage/notes";
import type { ManagedSession } from "@/lib/manage/sessions";
import { PAST_SESSION } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";

export async function ReadOnlySession({
  session,
  supabase,
  timeFormat,
}: {
  session: ManagedSession;
  supabase: SupabaseClient;
  timeFormat: TimeFormat;
}) {
  const [roster, current, archived] = await Promise.all([
    supabase
      .from("session_roster")
      .select("signup_id, player_name, character_name")
      .eq("session_id", session.id)
      .eq("status", "confirmed")
      .order("created_at")
      .overrideTypes<{ signup_id: string; player_name: string; character_name: string }[], { merge: false }>(),
    loadNotes(supabase, false),
    loadNotes(supabase, true),
  ]);
  if (roster.error) throw new Error(`Couldn't load the players: ${roster.error.message}`);
  const players = roster.data ?? [];
  const notes = [...(current ?? []), ...(archived ?? [])]
    .filter((n) => n.session_id === session.id)
    .sort((a, b) => a.sent_at.localeCompare(b.sent_at));

  return (
    <>
      <h1>{session.title}</h1>
      <p role="note" className="return-note">
        {PAST_SESSION.readOnly}
      </p>
      <p>
        {formatSessionTime(session.starts_at, session.ends_at, session.venue_timezone, timeFormat)}
        <br />
        {session.table_label}
      </p>
      {session.description && <p className="pre-line">{session.description}</p>}
      <section className="profile-section">
        <h2>Players</h2>
        {players.length === 0 ? (
          <p className="muted">{PAST_SESSION.noPlayers}</p>
        ) : (
          <ul>
            {players.map((p) => (
              <li key={p.signup_id}>
                {p.player_name} ({p.character_name})
              </li>
            ))}
          </ul>
        )}
      </section>
      <section className="profile-section">
        <h2>Notes from players</h2>
        {notes.length === 0 ? (
          <p className="muted">{PAST_SESSION.noNotes}</p>
        ) : (
          <ul>
            {notes.map((n) => (
              <li key={n.id}>
                <strong>{n.player_name}:</strong> <span className="pre-line">{n.body}</span>
              </li>
            ))}
          </ul>
        )}
      </section>
      <section className="profile-section">
        <h2>Recap</h2>
        {session.recap?.trim() ? (
          <p className="pre-line">{session.recap}</p>
        ) : (
          <p className="muted">{PAST_SESSION.noRecap}</p>
        )}
      </section>
    </>
  );
}

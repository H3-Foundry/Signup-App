// One session on the public board. Server Component; only the signup part
// (SignupPanel) runs in the browser.
import type { BoardSession, RosterEntry } from "@/lib/board/data";
import { formatLevels, formatSessionTime, isoStart, seatsLabel } from "@/lib/board/format";
import { sessionCardPath, sessionPagePath } from "@/lib/board/return-to";
import { SignupPanel, type PanelMode } from "./SignupPanel";
import type { TimeFormat } from "@/lib/time/format-pref";

export function SessionCard({
  session: s,
  roster,
  panel,
  timeFormat,
  ownPage = false,
}: {
  session: BoardSession;
  roster: RosterEntry[];
  panel: PanelMode | null;
  timeFormat: TimeFormat;
  // On /sessions/<id>, where this card is the whole page.
  ownPage?: boolean;
}) {
  const Title = ownPage ? "h1" : "h2";
  const cancelled = s.status === "cancelled";
  const full = s.seats_left <= 0;
  const confirmed = roster.filter((r) => r.status === "confirmed");
  const waitlist = roster
    .filter((r) => r.status === "waitlist")
    .sort((a, b) => (a.waitlist_position ?? 0) - (b.waitlist_position ?? 0));

  return (
    <article className={`session-card${cancelled ? " is-cancelled" : ""}`} aria-labelledby={`s-${s.id}`}>
      <p className="session-tags">
        <span className="tag">{s.campaign_name}</span>
        <span className="tag tag-quiet">{s.campaign_type_label}</span>
      </p>

      <Title id={`s-${s.id}`}>{s.title}</Title>

      <p className="session-when">
        <time dateTime={isoStart(s.starts_at)}>
          {formatSessionTime(s.starts_at, s.ends_at, s.venue_timezone, timeFormat)}
        </time>
      </p>

      <dl className="session-facts">
        <dt>Where</dt>
        <dd>
          {s.table_name} · {s.venue_name}
        </dd>
        <dt>DM</dt>
        <dd>{s.dm_name ?? "To be announced"}</dd>
        <dt>Level</dt>
        <dd>{formatLevels(s.min_level, s.max_level)}</dd>
      </dl>

      {cancelled ? (
        <p className="seat-status status-cancelled">Cancelled</p>
      ) : (
        <div className="seat-status-row">
          <p className={`seat-status ${full ? "status-full" : "status-open"}`}>{seatsLabel(s.seats_left, s.seats_held)}</p>
          <p className="muted">
            {s.seats_taken} of {s.seat_cap} taken
            {s.seats_held ? `, ${s.seats_held} held` : ""}
          </p>
          <span className="seat-dots" aria-hidden="true">
            {Array.from({ length: s.seat_cap }, (_, i) => (
              <span key={i} className={i < s.seats_taken ? "dot dot-taken" : "dot"} />
            ))}
          </span>
        </div>
      )}

      {s.description ? <p className="session-description">{s.description}</p> : null}

      {panel ? (
        <SignupPanel
          sessionId={s.id}
          mode={panel}
          returnPath={ownPage ? sessionPagePath(s.id) : sessionCardPath(s.id)}
        />
      ) : null}

      {cancelled ? null : (
        <details className="roster">
          <summary>
            Roster ({confirmed.length}
            {waitlist.length > 0 ? `, ${waitlist.length} waiting` : ""})
          </summary>
          {confirmed.length === 0 ? (
            <p className="muted">No one has signed up yet.</p>
          ) : (
            <RosterList entries={confirmed} />
          )}
          {waitlist.length > 0 ? (
            <>
              <h3>Waitlist</h3>
              <RosterList entries={waitlist} ordered />
            </>
          ) : null}
        </details>
      )}
    </article>
  );
}

function RosterList({ entries, ordered = false }: { entries: RosterEntry[]; ordered?: boolean }) {
  const items = entries.map((r) => {
    const detail = [r.species, r.classes].filter(Boolean).join(" · ");
    return (
      <li key={r.signup_id}>
        <strong>{r.character_name}</strong> <span className="muted">({r.player_name})</span>
        {detail ? <span className="roster-detail">{detail}</span> : null}
      </li>
    );
  });
  return ordered ? <ol className="roster-list">{items}</ol> : <ul className="roster-list">{items}</ul>;
}

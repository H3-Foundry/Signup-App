// One past session with its recap, folded away until the player opens it.
// Used on the board (3 most recent) and on each campaign page (all of them).
// The recap is shown as plain text: React escapes it, so whatever a DM types
// can't inject HTML.
import Link from "next/link";
import type { PastSession } from "@/lib/recaps/data";
import { formatSessionDate, isoStart } from "@/lib/board/format";

export function PastSessionCard({
  session: s,
  showCampaign,
  open = false,
}: {
  session: PastSession;
  // On the board, sessions from different campaigns are mixed, so each one
  // names its campaign and links to that campaign's page.
  showCampaign: boolean;
  open?: boolean;
}) {
  return (
    <article className="past-session" aria-labelledby={`p-${s.id}`}>
      {showCampaign ? (
        <p className="session-tags">
          <span className="tag">{s.campaign_name}</span>
        </p>
      ) : null}
      <h3 id={`p-${s.id}`}>{s.title}</h3>
      <p className="muted">
        <time dateTime={isoStart(s.starts_at)}>{formatSessionDate(s.starts_at, s.venue_timezone)}</time>
        {s.dm_name ? ` · DM ${s.dm_name}` : null}
      </p>
      <details className="recap" open={open}>
        <summary>Recap</summary>
        {s.recap?.trim() ? (
          <p className="recap-text">{s.recap}</p>
        ) : (
          <p className="muted">No recap yet.</p>
        )}
      </details>
      {showCampaign ? (
        <p>
          <Link href={`/campaigns/${s.campaign_id}`}>All past sessions of {s.campaign_name}</Link>
        </p>
      ) : null}
    </article>
  );
}

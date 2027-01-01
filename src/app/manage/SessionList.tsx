// A list of sessions on the DM/admin pages: when, title, status, seats.
// Shown in the order given, except that cancelled sessions go last.
import Link from "next/link";
import { formatSessionTime } from "@/lib/board/format";
import { cancelledLast } from "@/lib/cancelled-last";
import type { ManagedSession } from "@/lib/manage/sessions";
import type { TimeFormat } from "@/lib/time/format-pref";

const STATUS_LABEL = { draft: "Draft", published: "Published", cancelled: "Cancelled" } as const;

export function SessionList({
  sessions,
  now,
  timeFormat,
}: {
  sessions: ManagedSession[];
  now: Date;
  timeFormat: TimeFormat;
}) {
  if (sessions.length === 0) return <p className="muted">No sessions yet.</p>;
  return (
    <ul className="manage-list">
      {cancelledLast(sessions).map((s) => {
        const past = new Date(s.ends_at) <= now;
        return (
          <li key={s.id} className={s.status === "cancelled" ? "muted" : undefined}>
            <Link href={`/manage/sessions/${s.id}`}>{s.title}</Link>
            <br />
            <span className="muted hint">
              {formatSessionTime(s.starts_at, s.ends_at, s.venue_timezone, timeFormat)} ·{" "}
              {STATUS_LABEL[s.status]}
              {past && " · Ended"}
              {past && s.status !== "cancelled" && (s.recap?.trim() ? " · Recap written" : " · No recap yet")}{" "}
              · {s.confirmed}/{s.seat_cap} seats
            </span>
          </li>
        );
      })}
    </ul>
  );
}

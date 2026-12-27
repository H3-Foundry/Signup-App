// The two message lists (main and archived) share this page.
import Link from "next/link";
import { Suspense } from "react";
import { formatOpenTime, formatSessionDate } from "@/lib/board/format";
import { loadNotes, type SignupNote } from "@/lib/manage/notes";
import { NOTES } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { managerGate } from "../manage/gate";
import { ArchiveButton } from "./ArchiveButton";
import { MarkRead } from "./MarkRead";
import { NewTag } from "./NewTag";

const STATUS_LABEL = { confirmed: null, waitlist: "Waitlist", cancelled: "Cancelled" } as const;

export function MessagesPage({ archived }: { archived: boolean }) {
  return (
    <main className="page">
      <h1>Messages</h1>
      <Suspense fallback={<p className="muted">Loading messages…</p>}>
        <MessagesContent archived={archived} />
      </Suspense>
    </main>
  );
}

async function MessagesContent({ archived }: { archived: boolean }) {
  const gate = await managerGate(archived ? "/messages/archived" : "/messages", "Sign in to read messages.");
  if (!gate.ok) return gate.node;
  const notes = await loadNotes(gate.supabase, archived);
  if (!notes) return <p className="muted">{NOTES.unavailable}</p>;

  return (
    <>
      <ul className="manage-tabs">
        <li>
          <Link href="/messages" aria-current={archived ? undefined : "page"}>
            Messages
          </Link>
        </li>
        <li>
          <Link href="/messages/archived" aria-current={archived ? "page" : undefined}>
            Archived
          </Link>
        </li>
      </ul>
      {notes.length === 0 ? (
        <p className="muted">{archived ? NOTES.emptyArchive : NOTES.empty}</p>
      ) : (
        <ul className="note-list">
          {notes.map((n) => (
            <NoteItem key={n.id} note={n} archived={archived} timeFormat={gate.manager.timeFormat} />
          ))}
        </ul>
      )}
      <MarkRead ids={notes.filter((n) => n.unread).map((n) => n.id)} />
    </>
  );
}

function NoteItem({ note: n, archived, timeFormat }: { note: SignupNote; archived: boolean; timeFormat: TimeFormat }) {
  const status = STATUS_LABEL[n.signup_status];
  // A session without its own title is named after its campaign.
  const session = `${n.session_title === n.campaign_name ? "" : `${n.session_title}, `}${formatSessionDate(n.starts_at, n.venue_timezone)}`;
  return (
    <li>
      <p>
        <strong>{n.player_name}</strong> · {n.character_name} <NewTag unread={n.unread} />{" "}
        {status && <span className="tag tag-quiet">{status}</span>}
      </p>
      <p className="muted hint">
        {n.campaign_name} · <Link href={`/manage/sessions/${n.session_id}`}>{session}</Link>
      </p>
      <p className="note-body">{n.body}</p>
      <p className="muted hint">
        Sent <time dateTime={new Date(n.sent_at).toISOString()}>{formatOpenTime(n.sent_at, n.venue_timezone, timeFormat)}</time>
      </p>
      <ArchiveButton id={n.id} archived={archived} from={n.player_name} />
    </li>
  );
}

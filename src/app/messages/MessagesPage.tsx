// The two message lists (main and archived) share this page.
import Link from "next/link";
import { Suspense } from "react";
import { formatOpenTime, formatSessionDate } from "@/lib/board/format";
import { loadNewUsers, loadNotes, type NewUserNotice, type SignupNote } from "@/lib/manage/notes";
import { NOTES } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { managerGate } from "../manage/gate";
import { ArchiveButton } from "./ArchiveButton";
import { MarkRead } from "./MarkRead";
import { NewTag } from "./NewTag";
import { PageMain } from "../PageMain";

const STATUS_LABEL = { confirmed: null, waitlist: "Waitlist", cancelled: "Cancelled" } as const;

export function MessagesPage({ archived }: { archived: boolean }) {
  return (
    <PageMain>
      <h1>Messages</h1>
      <Suspense fallback={<p className="muted">Loading messages…</p>}>
        <MessagesContent archived={archived} />
      </Suspense>
    </PageMain>
  );
}

async function MessagesContent({ archived }: { archived: boolean }) {
  const gate = await managerGate(archived ? "/messages/archived" : "/messages", "Sign in to read messages.");
  if (!gate.ok) return gate.node;
  const [notes, newUsers] = await Promise.all([
    loadNotes(gate.supabase, archived),
    loadNewUsers(gate.supabase, archived),
  ]);
  if (!notes) return <p className="muted">{NOTES.unavailable}</p>;

  // One list, newest first.
  const props = { archived, timeFormat: gate.manager.timeFormat };
  const items = [
    ...notes.map((n) => ({ at: n.sent_at, node: <NoteItem key={n.id} note={n} {...props} /> })),
    ...newUsers.map((n) => ({ at: n.joined_at, node: <NewUserItem key={n.id} notice={n} {...props} /> })),
  ].sort((a, b) => Date.parse(b.at) - Date.parse(a.at));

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
      {items.length === 0 ? (
        <p className="muted">{archived ? NOTES.emptyArchive : NOTES.empty}</p>
      ) : (
        <ul className="note-list">{items.map((i) => i.node)}</ul>
      )}
      <MarkRead
        noteIds={notes.filter((n) => n.unread).map((n) => n.id)}
        newUserIds={newUsers.filter((n) => n.unread).map((n) => n.id)}
      />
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
      <ArchiveButton kind="note" id={n.id} archived={archived} about={`message from ${n.player_name}`} />
    </li>
  );
}

function NewUserItem({ notice: n, archived, timeFormat }: { notice: NewUserNotice; archived: boolean; timeFormat: TimeFormat }) {
  return (
    <li>
      <p>
        <strong>{n.player_name}</strong> has joined the app <NewTag unread={n.unread} />
      </p>
      <p className="muted hint">Discord name: {n.discord_username ?? "unknown"}</p>
      <p className="muted hint">
        Joined <time dateTime={new Date(n.joined_at).toISOString()}>{formatOpenTime(n.joined_at, n.timezone, timeFormat)}</time>
      </p>
      <ArchiveButton kind="new_user" id={n.id} archived={archived} about={`${n.player_name} has joined`} />
    </li>
  );
}

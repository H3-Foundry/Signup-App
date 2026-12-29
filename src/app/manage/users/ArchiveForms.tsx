"use client";

// Archive (Users) and Restore (Archived). Archiving first shows which games
// need another DM, or which upcoming places the player loses.
import Link from "next/link";
import { useActionState, useState } from "react";
import { formatOpenTime } from "@/lib/board/format";
import { ARCHIVE } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { archivePlayer, restorePlayer, type ArchiveState } from "./actions";

export function ArchiveForm({
  profileId,
  name,
  timeFormat,
}: {
  profileId: string;
  name: string;
  timeFormat: TimeFormat;
}) {
  const [state, action, pending] = useActionState(archivePlayer, null);
  // The answer the user went back from: it isn't shown again.
  const [dismissed, setDismissed] = useState<ArchiveState>(null);
  const shown = state !== dismissed ? state : null;

  if (shown?.places) {
    return (
      <form action={action}>
        <input type="hidden" name="profile_id" value={profileId} />
        <input type="hidden" name="confirmed" value="yes" />
        <div className="confirm-row" role="group" aria-label={ARCHIVE.confirm(name)}>
          <p>
            <strong>{ARCHIVE.confirm(name)}</strong>
          </p>
          {shown.places.length === 0 ? (
            <p>{ARCHIVE.losesNothing}</p>
          ) : (
            <>
              <p>{ARCHIVE.losesPlaces}</p>
              <ul className="moves-list">
                {shown.places.map((p) => (
                  <li key={`${p.title} ${p.starts_at}`}>
                    {p.title}, {formatOpenTime(p.starts_at, p.venue_timezone, timeFormat)}
                    {p.signup_status === "waitlist" && " (waitlist)"}
                  </li>
                ))}
              </ul>
            </>
          )}
          <p>{ARCHIVE.noMessages(shown.places.length > 0)}</p>
          <div className="button-row">
            <button type="submit" className="btn btn-danger" disabled={pending}>
              {pending ? "Archiving…" : "Yes, archive"}
            </button>
            <button type="button" className="btn btn-secondary" onClick={() => setDismissed(state)} disabled={pending}>
              Go back
            </button>
          </div>
        </div>
      </form>
    );
  }

  return (
    <form action={action}>
      <input type="hidden" name="profile_id" value={profileId} />
      <button type="submit" className="btn btn-secondary" aria-label={`Archive ${name}`} disabled={pending}>
        {pending ? "Checking…" : "Archive"}
      </button>
      {shown?.message && (
        <p role="alert" className="error">
          {shown.message}
        </p>
      )}
      {shown?.blockers && (
        <div role="alert">
          <p className="error">{ARCHIVE.blocked(name)}</p>
          <ul className="moves-list">
            {shown.blockers.map((b) => (
              <li key={b.session_id ?? b.campaign_id}>
                {b.session_id && b.starts_at && b.venue_timezone ? (
                  <>
                    <Link href={`/manage/sessions/${b.session_id}`}>{b.title}</Link> ({b.campaign_name}),{" "}
                    {formatOpenTime(b.starts_at, b.venue_timezone, timeFormat)}
                  </>
                ) : (
                  <>
                    <Link href={`/manage/campaigns/${b.campaign_id}`}>{b.campaign_name}</Link> {ARCHIVE.noOtherDm}
                  </>
                )}
              </li>
            ))}
          </ul>
        </div>
      )}
    </form>
  );
}

export function RestoreForm({ profileId, name }: { profileId: string; name: string }) {
  const [state, action, pending] = useActionState(restorePlayer, null);
  return (
    <form action={action}>
      <input type="hidden" name="profile_id" value={profileId} />
      <button type="submit" className="btn btn-secondary" aria-label={`Restore ${name}`} disabled={pending}>
        {pending ? "Restoring…" : "Restore"}
      </button>
      {state?.message && (
        <p role="alert" className="error">
          {state.message}
        </p>
      )}
    </form>
  );
}

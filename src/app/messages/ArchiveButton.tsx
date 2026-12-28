"use client";

import { useActionState } from "react";
import { archiveNote } from "./actions";

export function ArchiveButton({ id, archived, from }: { id: string; archived: boolean; from: string }) {
  const [error, action, pending] = useActionState(archiveNote, null);
  const label = archived ? "Move back to messages" : "Archive";
  return (
    <form action={action}>
      <input type="hidden" name="id" value={id} />
      <input type="hidden" name="archive" value={archived ? "no" : "yes"} />
      <button type="submit" className="btn btn-secondary" disabled={pending} aria-label={`${label}: message from ${from}`}>
        {pending ? "Moving…" : label}
      </button>
      {error && !pending && (
        <p role="alert" className="error">
          {error}
        </p>
      )}
    </form>
  );
}

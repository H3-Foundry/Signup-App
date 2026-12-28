"use client";

import { useActionState } from "react";
import { archiveNote } from "./actions";

type Props = {
  kind: "note" | "new_user";
  id: string;
  archived: boolean;
  about: string; // read out by screen readers: "message from Alex"
};

export function ArchiveButton({ kind, id, archived, about }: Props) {
  const [error, action, pending] = useActionState(archiveNote, null);
  const label = archived ? "Move back to messages" : "Archive";
  return (
    <form action={action}>
      <input type="hidden" name="kind" value={kind} />
      <input type="hidden" name="id" value={id} />
      <input type="hidden" name="archive" value={archived ? "no" : "yes"} />
      <button type="submit" className="btn btn-secondary" disabled={pending} aria-label={`${label}: ${about}`}>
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

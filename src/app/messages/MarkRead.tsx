"use client";

// Opening the list counts as reading it. Done from the browser after the page
// shows, not while the server renders it, because links are prefetched.
import { startTransition, useEffect } from "react";
import { markNotesRead } from "./actions";

export function MarkRead({ noteIds, newUserIds }: { noteIds: string[]; newUserIds: string[] }) {
  const notes = noteIds.join(",");
  const newUsers = newUserIds.join(",");
  useEffect(() => {
    if (!notes && !newUsers) return;
    const ids = (key: string) => (key ? key.split(",") : []);
    startTransition(() => markNotesRead(ids(notes), ids(newUsers)));
  }, [notes, newUsers]);
  return null;
}

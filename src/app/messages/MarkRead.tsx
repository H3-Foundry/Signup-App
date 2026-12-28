"use client";

// Opening the list counts as reading it. Done from the browser after the page
// shows, not while the server renders it, because links are prefetched.
import { startTransition, useEffect } from "react";
import { markNotesRead } from "./actions";

export function MarkRead({ ids }: { ids: string[] }) {
  const key = ids.join(",");
  useEffect(() => {
    if (key) startTransition(() => markNotesRead(key.split(",")));
  }, [key]);
  return null;
}

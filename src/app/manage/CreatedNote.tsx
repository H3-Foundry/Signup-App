"use client";

// "Campaign created." after making one. The new page's address carries
// ?created=1; dropping it here keeps the note from showing again on a reload.
import { useEffect, type ReactNode } from "react";

export function CreatedNote({ children }: { children: ReactNode }) {
  useEffect(() => {
    const url = new URL(window.location.href);
    if (!url.searchParams.has("created")) return;
    url.searchParams.delete("created");
    window.history.replaceState(null, "", url);
  }, []);
  return (
    <p role="status" className="return-note">
      {children}
    </p>
  );
}

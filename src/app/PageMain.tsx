"use client";

// The frame around every page. Next.js keeps a page you leave and shows it
// again as it was: open panels, half-typed text and "Saved." included. The
// owner wants a page you come back to to look as if just loaded (2026-12-29),
// so its contents start over. Every page uses this instead of <main>.
import { Fragment, useEffect, useState, type ReactNode } from "react";

export function PageMain({ children }: { children: ReactNode }) {
  const [visit, setVisit] = useState(0);
  // The cleanup runs when the page is hidden, and also when it's removed,
  // where it does nothing.
  useEffect(() => () => setVisit((v) => v + 1), []);
  return (
    <main className="page">
      <Fragment key={visit}>{children}</Fragment>
    </main>
  );
}

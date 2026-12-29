"use client";

// The frame around every page. Next.js keeps a page you leave and shows it
// again as it was: open panels, half-typed text and "Saved." included. The
// owner wants a page you come back to to look as if just loaded (2026-12-29),
// so its contents start over. Every page uses this instead of <main>.
import { Fragment, useEffect, useRef, useState, type ReactNode } from "react";
import { REFRESHED_EVENT } from "./RefreshOnBack";

export function PageMain({ children }: { children: ReactNode }) {
  const [visit, setVisit] = useState(0);
  // Typed, picked or clicked something since coming back: don't take it away.
  const touched = useRef(false);

  useEffect(() => {
    touched.current = false;
    // Current data has arrived after the back button: fill the forms again.
    const onRefreshed = () => {
      if (!touched.current) setVisit((v) => v + 1);
    };
    window.addEventListener(REFRESHED_EVENT, onRefreshed);
    // The cleanup runs when the page is hidden, and also when it's removed,
    // where setVisit does nothing.
    return () => {
      window.removeEventListener(REFRESHED_EVENT, onRefreshed);
      setVisit((v) => v + 1);
    };
  }, []);

  const touch = () => {
    touched.current = true;
  };
  return (
    <main className="page" onInputCapture={touch} onClickCapture={touch}>
      <Fragment key={visit}>{children}</Fragment>
    </main>
  );
}

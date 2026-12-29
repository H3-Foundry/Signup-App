"use client";

// Next.js keeps a page you leave and shows it again as it was, with open
// panels and "Moved." still there. Whatever is inside this starts over instead.
import { Fragment, useEffect, useState, type ReactNode } from "react";

export function FreshOnReturn({ children }: { children: ReactNode }) {
  const [visit, setVisit] = useState(0);
  // The cleanup runs when the page is hidden, and also when it's removed,
  // where it does nothing.
  useEffect(() => () => setVisit((v) => v + 1), []);
  return <Fragment key={visit}>{children}</Fragment>;
}

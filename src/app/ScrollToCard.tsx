"use client";

// After the profile page sends a player back to "/#s-<session id>", scroll
// that session's card into view. A redirect from a server action doesn't
// scroll to the hash by itself, and the cards stream in after the page shell.
import { useEffect } from "react";

export function ScrollToCard() {
  useEffect(() => {
    const id = window.location.hash.slice(1);
    if (id.startsWith("s-")) document.getElementById(id)?.scrollIntoView({ block: "start" });
  }, []);
  return null;
}

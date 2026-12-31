"use client";

import { useEffect, useState } from "react";
import { safeNextPath } from "@/lib/safe-next";
import { createClient } from "@/lib/supabase/client";

export default function LoginButton() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // Back from Discord: some browsers show this page exactly as it was left,
  // with the button still waiting. "persisted" is true only in that case.
  useEffect(() => {
    const onShow = (event: PageTransitionEvent) => {
      if (event.persisted) setBusy(false);
    };
    window.addEventListener("pageshow", onShow);
    return () => window.removeEventListener("pageshow", onShow);
  }, []);

  async function signIn() {
    setBusy(true);
    setError(null);
    const supabase = createClient();
    // Return to the page that sent the player here (e.g. the board's "Sign in
    // to sign up"), or the profile page. safeNextPath only allows paths on
    // this site, and the callback checks it again.
    const next = safeNextPath(new URLSearchParams(window.location.search).get("next"));
    // Sends the browser to Discord. Discord sends it to Supabase, which sends
    // it back to /auth/callback on whatever site this page is served from.
    const { error } = await supabase.auth.signInWithOAuth({
      provider: "discord",
      options: { redirectTo: `${window.location.origin}/auth/callback?next=${encodeURIComponent(next)}` },
    });
    if (error) {
      setError(error.message);
      setBusy(false);
    }
  }

  return (
    <>
      <button type="button" onClick={signIn} disabled={busy} className="btn">
        {busy ? "Opening Discord…" : "Sign in with Discord"}
      </button>
      {error && <p role="alert" className="error">Couldn&apos;t start sign-in: {error}</p>}
    </>
  );
}

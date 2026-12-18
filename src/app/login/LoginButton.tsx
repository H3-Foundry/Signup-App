"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";

export default function LoginButton() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function signIn() {
    setBusy(true);
    setError(null);
    const supabase = createClient();
    // Sends the browser to Discord. Discord sends it to Supabase, which sends
    // it back to /auth/callback on whatever site this page is served from.
    const { error } = await supabase.auth.signInWithOAuth({
      provider: "discord",
      options: { redirectTo: `${window.location.origin}/auth/callback?next=/account` },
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

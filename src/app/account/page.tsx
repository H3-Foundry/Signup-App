// "Signed in as…" check. Reads the verified login claims, then the player's
// own profile row through row-level security (a player can read only their
// own row), which proves the signup trigger and RLS both work.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { createClient } from "@/lib/supabase/server";
import { signOut } from "./actions";

export const metadata: Metadata = { title: "Account · D&D Session Signup" };

async function AccountDetails() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;

  if (!userId) {
    return (
      <>
        <p>You&apos;re not signed in.</p>
        <p>
          <Link href="/login" className="btn">Sign in with Discord</Link>
        </p>
      </>
    );
  }

  const { data: profile, error } = await supabase
    .from("profiles")
    .select("display_name, discord_username, discord_id, role, created_at")
    .eq("id", userId)
    .maybeSingle();

  return (
    <>
      {profile ? (
        <>
          <p>
            Signed in as <strong>{profile.display_name}</strong>
          </p>
          <dl className="facts">
            <dt>Discord username</dt>
            <dd>{profile.discord_username ?? "(none)"}</dd>
            <dt>Discord ID</dt>
            <dd>{profile.discord_id ?? "(none)"}</dd>
            <dt>Role</dt>
            <dd>{profile.role}</dd>
            <dt>Profile created</dt>
            <dd>{new Date(profile.created_at).toLocaleString()}</dd>
          </dl>
        </>
      ) : (
        <p role="alert" className="error">
          Signed in, but no profile row was found
          {error ? `: ${error.message}` : "."} The signup trigger may not have run.
        </p>
      )}
      <form action={signOut}>
        <button type="submit" className="btn btn-secondary">Sign out</button>
      </form>
    </>
  );
}

export default function AccountPage() {
  return (
    <main className="page">
      <h1>Your account</h1>
      <Suspense fallback={<p className="muted">Checking sign-in…</p>}>
        <AccountDetails />
      </Suspense>
    </main>
  );
}

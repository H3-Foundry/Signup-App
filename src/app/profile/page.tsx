// Profile page: the player's display name and their characters (add, rename,
// activate, deactivate). Characters are never deleted; deactivate instead.
// Everything here is read and written as the signed-in player, so row-level
// security limits it to their own profile and characters.
import type { Metadata } from "next";
import Link from "next/link";
import { connection } from "next/server";
import { Suspense } from "react";
import { createClient } from "@/lib/supabase/server";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { loadCampaignOptions, loadCharacters, loadProfile } from "@/lib/profile/data";
import { signOut } from "./actions";
import { AddCharacterForm, CharacterItem, DisplayNameForm } from "./ProfileForms";

export const metadata: Metadata = { title: "Your profile · D&D Session Signup" };

async function ProfileContent() {
  // Always render per request. Without this, a build with no Supabase env vars
  // would prerender the "not connected" notice as a static page.
  await connection();

  if (!hasSupabaseEnv()) {
    return (
      <p className="muted" role="status">
        Sign-in isn&apos;t connected to a database on this deployment yet.
      </p>
    );
  }

  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;

  if (!userId) {
    return (
      <>
        <p>Sign in to manage your profile and characters.</p>
        <p>
          <Link href="/login" className="btn">Sign in with Discord</Link>
        </p>
      </>
    );
  }

  const [profile, characters, campaigns] = await Promise.all([
    loadProfile(supabase, userId),
    loadCharacters(supabase, userId),
    loadCampaignOptions(supabase),
  ]);

  if (!profile) {
    return (
      <p role="alert" className="error">
        Signed in, but no profile row was found. The signup trigger may not have run.
      </p>
    );
  }

  const campaignNames = new Map(campaigns.map((c) => [c.id, c.name]));

  return (
    <>
      <section className="profile-section">
        <DisplayNameForm current={profile.display_name} />
        <p className="muted">
          Discord: {profile.discord_username ?? "(unknown)"}
          {profile.role !== "player" && <> · Role: {profile.role}</>}
        </p>
      </section>

      <section className="profile-section">
        <h2>Your characters</h2>
        {characters.length === 0 ? (
          <p className="muted">No characters yet. Add one below.</p>
        ) : (
          <ul className="character-list">
            {characters.map((c) => (
              <CharacterItem
                key={c.id}
                character={c}
                campaignName={c.campaign_id ? (campaignNames.get(c.campaign_id) ?? null) : null}
              />
            ))}
          </ul>
        )}
        <p className="muted hint">
          Characters can&apos;t be deleted. Deactivate one you no longer play. Only active
          characters can be used to sign up.
        </p>
      </section>

      <section className="profile-section">
        <h2>Add a character</h2>
        <AddCharacterForm campaigns={campaigns} />
      </section>

      <form action={signOut}>
        <button type="submit" className="btn btn-secondary">Sign out</button>
      </form>
    </>
  );
}

export default function ProfilePage() {
  return (
    <main className="page">
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Your profile</h1>
      <Suspense fallback={<p className="muted">Loading your profile…</p>}>
        <ProfileContent />
      </Suspense>
    </main>
  );
}

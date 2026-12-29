// Profile page: the player's display name and their characters (add, edit,
// activate, deactivate). Characters are never deleted; deactivate instead.
// Everything here is read and written as the signed-in player, so row-level
// security limits it to their own profile and characters.
import type { Metadata } from "next";
import Link from "next/link";
import { connection } from "next/server";
import { Suspense } from "react";
import { signedInClient } from "@/lib/supabase/server";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { isSessionId, sessionCardPath } from "@/lib/board/return-to";
import { loadCampaignOptions, loadCharacters, loadLatestTestMessage, loadMovableCharacters, loadProfile } from "@/lib/profile/data";
import { signOut } from "./actions";
import { nextCopyName } from "@/lib/profile/copy-name";
import { AddCharacterForm, CharacterItem, DiscordTestForm, DisplayNameForm, MessageSettingsForm, TimeFormatForm, WaitlistSettingsForm } from "./ProfileForms";
import { PageMain } from "../PageMain";

export const metadata: Metadata = { title: "Your profile · D&D Session Signup" };

type SearchParams = Promise<{ [key: string]: string | string[] | undefined }>;

// ?campaign=<id>&from=<session id> comes from a session card's "Go to your
// profile" link: pre-pick that campaign and return to the card afterwards.
async function ProfileContent({ searchParams }: { searchParams: SearchParams }) {
  const params = await searchParams;
  const returnTo = isSessionId(params.from) ? sessionCardPath(params.from) : null;
  const defaultCampaignId = typeof params.campaign === "string" ? params.campaign : "";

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

  const { supabase, userId } = await signedInClient();

  if (!userId) {
    // Come back with the same campaign and session after signing in.
    const query = new URLSearchParams();
    if (defaultCampaignId) query.set("campaign", defaultCampaignId);
    if (isSessionId(params.from)) query.set("from", params.from);
    const next = query.size > 0 ? `/profile?${query}` : "/profile";
    return (
      <>
        <p>Sign in to manage your profile and characters.</p>
        <p>
          <Link href={`/login?next=${encodeURIComponent(next)}`} className="btn">Sign in with Discord</Link>
        </p>
      </>
    );
  }

  const [profile, characters, campaigns, lastTest, movable] = await Promise.all([
    loadProfile(supabase, userId),
    loadCharacters(supabase, userId),
    loadCampaignOptions(supabase),
    loadLatestTestMessage(supabase, userId),
    loadMovableCharacters(supabase),
  ]);

  if (!profile) {
    return (
      <p role="alert" className="error">
        Signed in, but no profile row was found. The signup trigger may not have run.
      </p>
    );
  }

  const openCampaigns = campaigns.filter((c) => c.allows_signups);
  const names = characters.map((c) => c.name);
  const campaignsById = new Map(campaigns.map((c) => [c.id, c]));

  return (
    <>
      {returnTo && (
        <p role="status" className="return-note">
          Add or reactivate a character for that campaign, and you&apos;ll go straight back
          to the session to sign up. <a href="#add-character">Add a character</a> ·{" "}
          <Link href={returnTo}>Back to the session</Link>
        </p>
      )}
      <section className="profile-section">
        <DisplayNameForm current={profile.display_name} />
        <TimeFormatForm current={profile.time_format} />
        <p className="muted">
          Discord: {profile.discord_username ?? "(unknown)"}
          {profile.role !== "player" && <> · Role: {profile.role}</>}
        </p>
        {profile.role !== "player" && (
          <p>
            <Link href="/manage">Manage campaigns</Link>
          </p>
        )}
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
                campaign={c.campaign_id ? (campaignsById.get(c.campaign_id) ?? null) : null}
                openCampaigns={openCampaigns}
                canMove={movable?.has(c.id) ?? false}
                copyName={movable && !c.dm_blocked ? nextCopyName(c.name, names) : null}
                returnTo={returnTo}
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
        <h2 id="add-character">Add a character</h2>
        <AddCharacterForm
          campaigns={campaigns}
          canBeWithoutCampaign={movable !== null}
          defaultCampaignId={defaultCampaignId}
          returnTo={returnTo}
        />
      </section>

      {lastTest !== "unavailable" && (
        <section className="profile-section">
          <h2>Discord messages</h2>
          <DiscordTestForm last={lastTest} />
          {profile.messages && <MessageSettingsForm current={profile.messages} />}
          {profile.waitlist && <WaitlistSettingsForm current={profile.waitlist} />}
        </section>
      )}

      <form action={signOut}>
        <button type="submit" className="btn btn-secondary">Sign out</button>
      </form>
    </>
  );
}

export default function ProfilePage({ searchParams }: { searchParams: SearchParams }) {
  return (
    <PageMain>
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Your profile</h1>
      <Suspense fallback={<p className="muted">Loading your profile…</p>}>
        <ProfileContent searchParams={searchParams} />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/">← Session board</Link>
      </p>
    </PageMain>
  );
}

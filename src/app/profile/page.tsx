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
import { isSessionId, sessionCardPath } from "@/lib/board/return-to";
import { loadCampaignOptions, loadCharacters, loadLatestTestMessage, loadMovableCharacters, loadMessageSettings, loadDmSwitch, loadProfile, loadWaitlistSettings } from "@/lib/profile/data";
import { FreshOnReturn } from "../FreshOnReturn";
import { signOut } from "./actions";
import { nextCopyName } from "@/lib/profile/copy-name";
import { loadTimeFormat } from "@/lib/time/format-pref";
import { AddCharacterForm, CharacterItem, DiscordTestForm, DisplayNameForm, MessageSettingsForm, TimeFormatForm, WaitlistSettingsForm } from "./ProfileForms";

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

  const [profile, characters, campaigns, timeFormat, lastTest, waitlistSettings, messageSettings, reminders, newUsers, movable] = await Promise.all([
    loadProfile(supabase, userId),
    loadCharacters(supabase, userId),
    loadCampaignOptions(supabase),
    loadTimeFormat(supabase, userId),
    loadLatestTestMessage(supabase, userId),
    loadWaitlistSettings(supabase, userId),
    loadMessageSettings(supabase, userId),
    loadDmSwitch(supabase, userId, "notify_reminders"),
    loadDmSwitch(supabase, userId, "notify_new_users"),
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
        <TimeFormatForm current={timeFormat} />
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
          <FreshOnReturn>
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
          </FreshOnReturn>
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
          {messageSettings && (
            <MessageSettingsForm
              current={{
                ...messageSettings,
                notify_reminders: profile.role === "player" ? null : reminders,
                notify_new_users: profile.role === "admin" ? newUsers : null,
              }}
            />
          )}
          {waitlistSettings && <WaitlistSettingsForm current={waitlistSettings} />}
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
    <main className="page">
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
    </main>
  );
}

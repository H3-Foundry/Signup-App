// Profile page, first tab: the player's name, how times are shown, and signing
// out. Everything on the three tabs is read and written as the signed-in
// player, so row-level security limits it to their own profile and characters.
import type { Metadata } from "next";
import Link from "next/link";
import { loadProfile } from "@/lib/profile/data";
import { DisplayNameForm, SignOutForm, TimeFormatForm } from "./ProfileForms";
import { ProfileFrame, ProfileMissing, profileGate } from "./ProfileFrame";

export const metadata: Metadata = { title: "Your profile · D&D Session Signup" };

export default function ProfilePage() {
  return (
    <ProfileFrame tab="profile">
      <ProfileContent />
    </ProfileFrame>
  );
}

async function ProfileContent() {
  const gate = await profileGate("/profile");
  if (!gate.ok) return gate.node;
  const profile = await loadProfile(gate.supabase, gate.userId);
  if (!profile) return <ProfileMissing />;

  return (
    <>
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

      <SignOutForm />
    </>
  );
}

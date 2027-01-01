// Profile page, Notifications tab: what the app messages the player about on
// Discord, and a test message.
import type { Metadata } from "next";
import { DISCORD_MESSAGES } from "@/lib/messages";
import { loadLatestTestMessage, loadProfile } from "@/lib/profile/data";
import { DiscordTestForm, MessageSettingsForm, WaitlistSettingsForm } from "../ProfileForms";
import { ProfileFrame, ProfileMissing, profileGate } from "../ProfileFrame";

export const metadata: Metadata = { title: "Your notifications · D&D Session Signup" };

export default function NotificationsPage() {
  return (
    <ProfileFrame tab="notifications">
      <NotificationsContent />
    </ProfileFrame>
  );
}

async function NotificationsContent() {
  const gate = await profileGate("/profile/notifications");
  if (!gate.ok) return gate.node;
  const [profile, lastTest] = await Promise.all([
    loadProfile(gate.supabase, gate.userId),
    loadLatestTestMessage(gate.supabase, gate.userId),
  ]);
  if (!profile) return <ProfileMissing />;
  // A database that doesn't have Discord messages yet.
  if (lastTest === "unavailable") return <p className="muted">{DISCORD_MESSAGES.unavailable}</p>;

  return (
    <section className="profile-section">
      <p className="callout">{DISCORD_MESSAGES.keepUnblocked}</p>
      <h2>Discord messages</h2>
      <DiscordTestForm last={lastTest} />
      {profile.messages && <MessageSettingsForm current={profile.messages} />}
      {profile.waitlist && <WaitlistSettingsForm current={profile.waitlist} />}
    </section>
  );
}

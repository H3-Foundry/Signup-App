// DM/admin home: the campaigns this user manages (all of them for admins),
// and a link to create a new one.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadManagedCampaigns, loadMovableCharacters } from "@/lib/manage/data";
import { loadDmSessions } from "@/lib/manage/sessions";
import { FreshOnReturn } from "../FreshOnReturn";
import { MoveCharacterForm } from "./MoveCharacterForm";
import { SessionList } from "./SessionList";
import { managerGate } from "./gate";

export const metadata: Metadata = { title: "Manage campaigns · D&D Session Signup" };

export default function ManagePage() {
  return (
    <main className="page">
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Manage campaigns</h1>
      <Suspense fallback={<p className="muted">Loading your campaigns…</p>}>
        <ManageContent />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/">← Session board</Link>
      </p>
    </main>
  );
}

async function ManageContent() {
  const gate = await managerGate("/manage");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;

  const now = new Date();
  const [campaigns, dmSessions, unplaced] = await Promise.all([
    loadManagedCampaigns(supabase, manager),
    loadDmSessions(supabase, manager.userId, now),
    manager.role === "admin" ? loadMovableCharacters(supabase, null) : null,
  ]);
  // Upcoming sessions where they're the named DM in someone else's campaign
  // (their own campaigns' sessions are on each campaign's page).
  const fillIns = dmSessions.filter(
    (s) => manager.role !== "admin" && !manager.staffOf.has(s.campaign_id),
  );

  return (
    <>
      <p>
        <Link href="/manage/campaigns/new" className="btn">
          New campaign
        </Link>
      </p>
      {manager.role === "admin" && (
        <p className="muted hint">You&apos;re an admin, so every campaign is listed.</p>
      )}
      {campaigns.length === 0 ? (
        <p className="muted">
          You don&apos;t run any campaigns yet. Create one, or ask an admin to add you to an
          existing campaign.
        </p>
      ) : (
        <ul className="manage-list">
          {campaigns.map((c) => (
            <li key={c.id}>
              <Link href={`/manage/campaigns/${c.id}`}>{c.name}</Link>
              <span className="muted">
                {" "}
                · {c.type_label} · {c.status_label}
                {!c.allows_signups && " (no signups)"}
              </span>
            </li>
          ))}
        </ul>
      )}
      {fillIns.length > 0 && (
        <section className="profile-section">
          <h2>Sessions you&apos;re filling in for</h2>
          <SessionList sessions={fillIns} now={now} timeFormat={manager.timeFormat} />
        </section>
      )}
      {/* Admins only. The campaigns list holds every campaign for them. */}
      {unplaced && unplaced.length > 0 && (
        <section className="profile-section">
          <h2>Characters without a campaign</h2>
          <FreshOnReturn>
            <MoveCharacterForm
              characters={unplaced}
              campaigns={campaigns.filter((c) => c.allows_signups)}
              canRemove={false}
            />
          </FreshOnReturn>
        </section>
      )}
    </>
  );
}

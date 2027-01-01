// DM/admin home: the campaigns this user manages (all of them for admins),
// and a link to create a new one.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { formatSessionTime } from "@/lib/board/format";
import { loadUnmarkedGames } from "@/lib/manage/attendance";
import { loadManagedCampaigns, loadMovableCharacters } from "@/lib/manage/data";
import { loadDmSessions, type ManagedSession } from "@/lib/manage/sessions";
import { ATTENDANCE } from "@/lib/messages";
import { CreatedNote } from "./CreatedNote";
import { MoveCharacterForm } from "./MoveCharacterForm";
import { SessionList } from "./SessionList";
import { managerGate } from "./gate";
import { PageMain } from "../PageMain";

export const metadata: Metadata = { title: "Manage campaigns · D&D Session Signup" };

export default function ManagePage({ searchParams }: PageProps<"/manage">) {
  return (
    <PageMain>
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Manage campaigns</h1>
      <Suspense fallback={<p className="muted">Loading your campaigns…</p>}>
        <ManageContent searchParams={searchParams} />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/">← Session board</Link>
      </p>
    </PageMain>
  );
}

async function ManageContent({ searchParams }: Pick<PageProps<"/manage">, "searchParams">) {
  const { cancelled } = await searchParams;
  const gate = await managerGate("/manage");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;

  const now = new Date();
  const [campaigns, dmSessions, pastDmSessions, unplaced, unmarked] = await Promise.all([
    loadManagedCampaigns(supabase, manager),
    loadDmSessions(supabase, manager.userId, now),
    loadDmSessions(supabase, manager.userId, now, true),
    manager.role === "admin" ? loadMovableCharacters(supabase, null) : null,
    loadUnmarkedGames(supabase),
  ]);
  // Upcoming sessions where they're the named DM in someone else's campaign
  // (their own campaigns' sessions are on each campaign's page).
  const elsewhere = (s: ManagedSession) => manager.role !== "admin" && !manager.staffOf.has(s.campaign_id);
  const fillIns = dmSessions.filter(elsewhere);
  // Ones they ran as a fill-in, or before they left the campaign.
  const pastElsewhere = pastDmSessions.filter(elsewhere);

  return (
    <>
      {cancelled === "1" && <CreatedNote>{ATTENDANCE.markedCancelled}</CreatedNote>}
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
      {unmarked.length > 0 && (
        <section className="profile-section">
          <h2>{ATTENDANCE.unmarked(unmarked.length)}</h2>
          <ul className="manage-list">
            {unmarked.map((g) => (
              <li key={g.session_id}>
                <Link href={`/manage/sessions/${g.session_id}`}>{g.title}</Link>
                <br />
                <span className="muted hint">
                  {g.campaign_name} ·{" "}
                  {formatSessionTime(g.starts_at, g.ends_at, g.venue_timezone, manager.timeFormat)} ·{" "}
                  {g.confirmed}/{g.seat_cap} seats
                </span>
              </li>
            ))}
          </ul>
        </section>
      )}
      {fillIns.length > 0 && (
        <section className="profile-section">
          <h2>Sessions you&apos;re filling in for</h2>
          <SessionList sessions={fillIns} now={now} timeFormat={manager.timeFormat} />
        </section>
      )}
      {pastElsewhere.length > 0 && (
        <section className="profile-section">
          <h2>Past sessions you ran in other campaigns</h2>
          <SessionList sessions={pastElsewhere} now={now} timeFormat={manager.timeFormat} />
        </section>
      )}
      {/* Admins only. The campaigns list holds every campaign for them. */}
      {unplaced && unplaced.length > 0 && (
        <section className="profile-section">
          <h2>Characters without a campaign</h2>
          <MoveCharacterForm
            characters={unplaced}
            campaigns={campaigns.filter((c) => c.allows_signups)}
            canRemove={false}
          />
        </section>
      )}
    </>
  );
}

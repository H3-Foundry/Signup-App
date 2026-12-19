// Edit one session. Visible to whoever the database lets read it as a
// manager: admins, the campaign's DMs, and the session's own (fill-in) DM.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { canEditCampaign, loadCampaignDetail } from "@/lib/manage/data";
import {
  loadDmOptions,
  loadSession,
  loadTableOptions,
  toLocalInput,
  toLocalParts,
} from "@/lib/manage/sessions";
import { SESSION_FORM } from "@/lib/messages";
import { RecapForm } from "../../RecapForm";
import { SessionForm } from "../../SessionForm";
import { managerGate } from "../../gate";

export const metadata: Metadata = { title: "Edit session · D&D Session Signup" };

type Props = PageProps<"/manage/sessions/[id]">;

export default function EditSessionPage({ params, searchParams }: Props) {
  return (
    <main className="page">
      <Suspense fallback={<p className="muted">Loading session…</p>}>
        <EditSessionContent params={params} searchParams={searchParams} />
      </Suspense>
    </main>
  );
}

async function EditSessionContent({ params, searchParams }: Props) {
  const { id } = await params;
  const { created } = await searchParams;
  const gate = await managerGate(`/manage/sessions/${id}`);
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;

  // RLS hides drafts from non-managers; a published session is readable by
  // anyone, so check management rights before showing the form.
  const session = await loadSession(supabase, id);
  if (!session) notFound();
  const campaign = await loadCampaignDetail(supabase, session.campaign_id);
  if (!campaign) notFound();

  const runsCampaign = canEditCampaign(manager, campaign.id);
  const isSessionDm = session.dm_id === manager.userId; // role already checked by the gate
  const back = (
    <p>
      {runsCampaign ? (
        <Link href={`/manage/campaigns/${campaign.id}`}>← {campaign.name}</Link>
      ) : (
        <Link href="/manage">← Manage campaigns</Link>
      )}
    </p>
  );
  if (!runsCampaign && !isSessionDm) {
    return (
      <>
        {back}
        <h1>{session.title}</h1>
        <p className="muted">{SESSION_FORM.notYours}</p>
      </>
    );
  }

  const [tables, dms] = await Promise.all([loadTableOptions(supabase), loadDmOptions(supabase)]);
  const tz = session.venue_timezone;
  const start = toLocalParts(session.starts_at, tz);
  const end = toLocalParts(session.ends_at, tz);
  const now = new Date();
  const ended = new Date(session.ends_at) <= now;
  const started = new Date(session.starts_at) <= now;

  return (
    <>
      {back}
      <h1>{session.title}</h1>
      {created === "1" && (
        <p role="status" className="return-note">
          Session created as {session.status === "draft" ? "a draft. Only DMs can see it until you publish it." : session.status + "."}
        </p>
      )}
      {session.confirmed > 0 && (
        <p role="note" className="return-note">
          {session.confirmed} player{session.confirmed === 1 ? " is" : "s are"} signed up. They
          aren&apos;t notified of changes yet, so tell them in Discord if you change the time
          or cancel.
        </p>
      )}
      {ended && <p className="muted">This session has ended.</p>}
      {/* Recap first once the session has started: that's what the DM comes
          back for. Cancelled sessions have no recap (the public pages skip them). */}
      {started && session.status !== "cancelled" && (
        <section className="profile-section" aria-labelledby="recap-heading">
          <h2 id="recap-heading">Recap</h2>
          <RecapForm sessionId={session.id} campaignId={campaign.id} current={session.recap ?? ""} />
        </section>
      )}
      <section className="profile-section" aria-labelledby="details-heading">
        <h2 id="details-heading">Session details</h2>
        <SessionForm
          sessionId={session.id}
          campaignName={campaign.name}
          tables={tables}
          dms={dms}
          canChangeDm={runsCampaign}
          timeFormat={manager.timeFormat}
          values={{
            title: session.title,
            date: start.date,
            start_time: start.time,
            end_time: end.time,
            table_id: session.table_id,
            seat_cap: session.seat_cap,
            min_level: session.min_level,
            max_level: session.max_level,
            description: session.description ?? "",
            dm_id: session.dm_id ?? "",
            status: session.status,
            general_open_at: toLocalInput(session.general_open_at, tz),
            priority_open_at: toLocalInput(session.priority_open_at, tz),
          }}
        />
      </section>
      <div className="bottom-nav">{back}</div>
    </>
  );
}

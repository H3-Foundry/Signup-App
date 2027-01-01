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
  playersAreTold,
  recapVersion,
  sessionAccess,
  sessionVersion,
  toLocalInput,
  toLocalParts,
  withCurrentDm,
} from "@/lib/manage/sessions";
import { loadAttendance, loadAttendanceSheet } from "@/lib/manage/attendance";
import { emptyTimesHint } from "@/lib/manage/open-times";
import { loadSessionRule } from "@/lib/manage/regulars";
import { SESSION_FORM } from "@/lib/messages";
import { AttendanceForm, DidntHappenForm } from "../../AttendanceForm";
import { RecapForm } from "../../RecapForm";
import { SessionForm } from "../../SessionForm";
import { managerGate } from "../../gate";
import { ReadOnlySession } from "./ReadOnlySession";
import { CreatedNote } from "../../CreatedNote";
import { PageMain } from "../../../PageMain";

export const metadata: Metadata = { title: "Edit session · D&D Session Signup" };

type Props = PageProps<"/manage/sessions/[id]">;

export default function EditSessionPage({ params, searchParams }: Props) {
  return (
    <PageMain>
      <Suspense fallback={<p className="muted">Loading session…</p>}>
        <EditSessionContent params={params} searchParams={searchParams} />
      </Suspense>
    </PageMain>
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
  const access = runsCampaign ? "edit" : await sessionAccess(supabase, session, manager.userId);
  const back = (
    <p>
      {runsCampaign ? (
        <Link href={`/manage/campaigns/${campaign.id}`}>← {campaign.name}</Link>
      ) : (
        <Link href="/manage">← Manage campaigns</Link>
      )}
    </p>
  );
  if (access === "read") {
    return (
      <>
        {back}
        <ReadOnlySession session={session} supabase={supabase} timeFormat={manager.timeFormat} />
      </>
    );
  }
  if (!access) {
    return (
      <>
        {back}
        <h1>{session.title}</h1>
        <p className="muted">{SESSION_FORM.notYours}</p>
      </>
    );
  }

  const now = new Date();
  const ended = new Date(session.ends_at) <= now;
  const started = new Date(session.starts_at) <= now;
  const [tables, dms, rule, attendance, sheet, told] = await Promise.all([
    loadTableOptions(supabase),
    loadDmOptions(supabase).then((all) => withCurrentDm(supabase, all, session)),
    loadSessionRule(supabase, session.id),
    started && session.status === "published" ? loadAttendance(supabase, session.id) : null,
    started && session.status === "published" ? loadAttendanceSheet(supabase, session.id) : null,
    playersAreTold(supabase, session),
  ]);
  const tz = session.venue_timezone;
  const start = toLocalParts(session.starts_at, tz);
  const end = toLocalParts(session.ends_at, tz);

  return (
    <>
      {back}
      <h1>{session.title}</h1>
      {created === "1" && (
        <CreatedNote>
          Session created as {session.status === "draft" ? "a draft. Only DMs can see it until you publish it." : session.status + "."}
        </CreatedNote>
      )}
      {session.confirmed > 0 && !started && session.status === "published" && (
        <p role="note" className="return-note">
          {told ? SESSION_FORM.playersTold(session.confirmed) : SESSION_FORM.playersNotTold(session.confirmed)}
        </p>
      )}
      {(session.status === "cancelled" || (ended && session.status !== "draft")) && runsCampaign && (
        <div className="return-note">
          <p>{session.status === "cancelled" ? SESSION_FORM.copyHint : SESSION_FORM.copyHintEnded}</p>
          <p>
            <Link className="btn" href={`/manage/campaigns/${campaign.id}/sessions/new?from=${session.id}`}>
              {SESSION_FORM.copyButton}
            </Link>
          </p>
        </div>
      )}
      {ended && (session.status === "draft" || !runsCampaign) && <p className="muted">This session has ended.</p>}
      {/* Null before the session starts, and on a database without attendance. */}
      {attendance && sheet && (
        <section className="profile-section" aria-labelledby="attendance-heading">
          <h2 id="attendance-heading">Attendance</h2>
          <AttendanceForm
            sessionId={session.id}
            people={attendance}
            marked={sheet.marked}
            guests={sheet.guests}
          />
          {ended && !sheet.marked && <DidntHappenForm sessionId={session.id} />}
        </section>
      )}
      {/* Recap before the details once the session has started: that's what the DM comes
          back for. Cancelled sessions have no recap (the public pages skip them). */}
      {started && session.status !== "cancelled" && (
        <section className="profile-section" aria-labelledby="recap-heading">
          <h2 id="recap-heading">Recap</h2>
          <RecapForm
            sessionId={session.id}
            campaignId={campaign.id}
            current={session.recap ?? ""}
            version={recapVersion(session.recap)}
          />
        </section>
      )}
      <section className="profile-section" aria-labelledby="details-heading">
        <h2 id="details-heading">Session details</h2>
        <SessionForm
          sessionId={session.id}
          version={sessionVersion({ ...session, ...rule })}
          campaignName={campaign.name}
          tables={tables}
          dms={dms}
          canChangeDm={runsCampaign}
          // Published before empty times had a default: it stays open.
          openDefaultHint={
            !rule || (session.status !== "draft" && !session.general_open_at)
              ? null
              : emptyTimesHint(campaign, manager.timeFormat)
          }
          timeFormat={manager.timeFormat}
          rule={rule}
          campaignRule={campaign}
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

// Create a session in one campaign. Its DMs and admins only (the database
// refuses anyone else). Pre-filled from the campaign's previous session.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { canEditCampaign, loadCampaignDetail } from "@/lib/manage/data";
import {
  loadCampaignSessions,
  loadDmOptions,
  loadTableOptions,
  newSessionDefaults,
} from "@/lib/manage/sessions";
import { emptyTimesHint } from "@/lib/manage/open-times";
import { regularsAvailable } from "@/lib/manage/regulars";
import { SESSION_FORM } from "@/lib/messages";
import { SessionForm } from "../../../../SessionForm";
import { managerGate } from "../../../../gate";
import { PageMain } from "../../../../../PageMain";

export const metadata: Metadata = { title: "New session · D&D Session Signup" };

type Props = PageProps<"/manage/campaigns/[id]/sessions/new">;

export default function NewSessionPage({ params }: Props) {
  return (
    <PageMain>
      <Suspense fallback={<p className="muted">Loading…</p>}>
        <NewSessionContent params={params} />
      </Suspense>
    </PageMain>
  );
}

async function NewSessionContent({ params }: { params: Props["params"] }) {
  const { id } = await params;
  const gate = await managerGate(`/manage/campaigns/${id}/sessions/new`);
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;

  const campaign = await loadCampaignDetail(supabase, id);
  if (!campaign) notFound();

  const back = (
    <p>
      <Link href={`/manage/campaigns/${campaign.id}`}>← {campaign.name}</Link>
    </p>
  );
  if (!canEditCampaign(manager, campaign.id)) {
    return (
      <>
        {back}
        <h1>New session</h1>
        <p className="muted">{SESSION_FORM.notYourCampaign}</p>
      </>
    );
  }

  const [sessions, tables, dms, regulars] = await Promise.all([
    loadCampaignSessions(supabase, campaign.id),
    loadTableOptions(supabase),
    loadDmOptions(supabase),
    regularsAvailable(supabase),
  ]);
  const now = new Date();
  const d = newSessionDefaults(sessions, campaign, manager.userId, now);
  // Don't pre-pick someone who is no longer a DM: the database would refuse.
  const dmId = d.dm_id && dms.some((x) => x.id === d.dm_id) ? d.dm_id : "";

  // A database without the regulars rule doesn't fill in empty times either.
  const hint = regulars
    ? emptyTimesHint(campaign, manager.timeFormat)
    : "Empty uses the campaign's time. If it has none, players can sign up as soon as the session is published.";

  return (
    <>
      {back}
      <h1>New session</h1>
      <p className="muted hint">
        {sessions.some((s) => s.status !== "cancelled" && new Date(s.starts_at) <= now)
          ? "Table, times, seat cap, levels and DM are copied from this campaign's last session that took place. Pick the date."
          : "No session of this campaign has taken place yet, so only its usual table and starting level are filled in."}
      </p>
      <SessionForm
        campaignId={campaign.id}
        campaignName={campaign.name}
        tables={tables}
        dms={dms}
        openDefaultHint={hint}
        timeFormat={manager.timeFormat}
        rule={regulars ? { regular_n: null, regular_m: null } : null}
        campaignRule={campaign}
        values={{
          title: "",
          date: "",
          start_time: d.start_time,
          end_time: d.end_time,
          table_id: d.table_id,
          seat_cap: d.seat_cap,
          min_level: d.min_level,
          max_level: d.max_level,
          description: "",
          dm_id: dmId,
          status: "draft",
          general_open_at: "",
          priority_open_at: "",
        }}
      />
      <div className="bottom-nav">{back}</div>
    </>
  );
}

// Create a session in one campaign. Its DMs and admins only (the database
// refuses anyone else). Pre-filled from the campaign's previous session, or
// with ?from=<id> from one of its cancelled or ended sessions.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { canEditCampaign, loadCampaignDetail } from "@/lib/manage/data";
import {
  lastPlayed,
  loadCampaignSessions,
  loadDmOptions,
  loadOwnOpenTimes,
  loadSession,
  loadTableOptions,
  newSessionDefaults,
  toLocalInput,
  toLocalParts,
} from "@/lib/manage/sessions";
import { emptyTimesHint } from "@/lib/manage/open-times";
import { loadSessionRule, regularsAvailable, type RegularRule } from "@/lib/manage/regulars";
import { SESSION_FORM } from "@/lib/messages";
import { nextCopyName } from "@/lib/profile/copy-name";
import { SessionForm, type SessionFormValues } from "../../../../SessionForm";
import { managerGate } from "../../../../gate";
import { PageMain } from "../../../../../PageMain";

export const metadata: Metadata = { title: "New session · D&D Session Signup" };

type Props = PageProps<"/manage/campaigns/[id]/sessions/new">;

export default function NewSessionPage({ params, searchParams }: Props) {
  return (
    <PageMain>
      <Suspense fallback={<p className="muted">Loading…</p>}>
        <NewSessionContent params={params} searchParams={searchParams} />
      </Suspense>
    </PageMain>
  );
}

async function NewSessionContent({ params, searchParams }: Props) {
  const { id } = await params;
  const { from } = await searchParams;
  const fromId = typeof from === "string" ? from : null;
  const gate = await managerGate(
    `/manage/campaigns/${id}/sessions/new${fromId ? `?from=${encodeURIComponent(fromId)}` : ""}`,
  );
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

  const [sessions, tables, dms, regulars, source] = await Promise.all([
    loadCampaignSessions(supabase, campaign.id),
    loadTableOptions(supabase),
    loadDmOptions(supabase),
    regularsAvailable(supabase),
    fromId ? loadSession(supabase, fromId) : null,
  ]);
  const now = new Date();
  const d = newSessionDefaults(sessions, campaign, manager.userId, now);
  // Don't pre-pick someone who is no longer a DM: the database would refuse.
  const stillDm = (dm: string | null) => (dm && dms.some((x) => x.id === dm) ? dm : "");

  let values: SessionFormValues = {
    title: "",
    date: "",
    start_time: d.start_time,
    end_time: d.end_time,
    table_id: d.table_id,
    seat_cap: d.seat_cap,
    min_level: d.min_level,
    max_level: d.max_level,
    description: "",
    dm_id: stillDm(d.dm_id),
    status: "draft",
    general_open_at: "",
    priority_open_at: "",
  };
  let rule: RegularRule | null = regulars ? { regular_n: null, regular_m: null } : null;

  // Everything a cancelled or ended session of this campaign had, except its
  // players, attendance and recap.
  const copy =
    source?.campaign_id === campaign.id &&
    (source.status === "cancelled" || (source.status !== "draft" && new Date(source.ends_at) <= now))
      ? source
      : null;
  // Its own name gets a number; the campaign's name is filled in on saving.
  const ownName = copy !== null && copy.title.trim() !== campaign.name.trim();
  const datePassed = copy !== null && new Date(copy.starts_at) <= now;
  if (copy) {
    const [sourceRule, open] = await Promise.all([
      loadSessionRule(supabase, copy.id),
      loadOwnOpenTimes(supabase, copy.id),
    ]);
    const tz = copy.venue_timezone;
    const start = toLocalParts(copy.starts_at, tz);
    // Opening times belong to the date. The usual ones are filled in on saving.
    const openAt = (iso: string | null) => (datePassed ? "" : toLocalInput(iso, tz));
    values = {
      title: ownName ? nextCopyName(copy.title, sessions.map((s) => s.title), 120) : "",
      date: datePassed ? "" : start.date,
      start_time: start.time,
      end_time: toLocalParts(copy.ends_at, tz).time,
      table_id: copy.table_id,
      seat_cap: copy.seat_cap,
      min_level: copy.min_level,
      max_level: copy.max_level,
      description: copy.description ?? "",
      dm_id: stillDm(copy.dm_id),
      status: "draft",
      general_open_at: openAt(open.general),
      priority_open_at: openAt(open.priority),
    };
    rule = sourceRule;
  }

  // A database without the regulars rule doesn't fill in empty times either.
  const hint = regulars
    ? emptyTimesHint(campaign, manager.timeFormat)
    : "Empty uses the campaign's time. If it has none, players can sign up as soon as the session is published.";

  return (
    <>
      {back}
      <h1>New session</h1>
      <p className="muted hint">
        {copy
          ? SESSION_FORM.copied(copy.title, datePassed)
          : lastPlayed(sessions, now)
            ? "Table, times, seat cap, levels and DM are copied from this campaign's last session that took place. Pick the date."
            : "No session of this campaign has taken place yet, so only its usual table and starting level are filled in."}
      </p>
      <SessionForm
        campaignId={campaign.id}
        copied={copy !== null}
        titleHint={copy && ownName ? SESSION_FORM.renameCopy(copy.title) : null}
        campaignName={campaign.name}
        tables={tables}
        dms={dms}
        openDefaultHint={hint}
        timeFormat={manager.timeFormat}
        rule={rule}
        campaignRule={campaign}
        values={values}
      />
      <div className="bottom-nav">{back}</div>
    </>
  );
}

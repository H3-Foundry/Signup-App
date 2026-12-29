// Per-campaign session log: every past session of one campaign, newest first,
// each with its recap. Public, like the board.
import Link from "next/link";
import { notFound } from "next/navigation";
import { connection } from "next/server";
import { Suspense } from "react";
import { loadCampaign, loadPastSessions } from "@/lib/recaps/data";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { PastSessionCard } from "../../PastSessionCard";
import { PageMain } from "../../PageMain";

export default function CampaignPage({ params }: PageProps<"/campaigns/[id]">) {
  return (
    <PageMain>
      <p>
        <Link href="/">← All upcoming sessions</Link>
      </p>
      <Suspense fallback={<p className="muted">Loading campaign…</p>}>
        <CampaignLog params={params} />
      </Suspense>
    </PageMain>
  );
}

async function CampaignLog({ params }: { params: PageProps<"/campaigns/[id]">["params"] }) {
  const { id } = await params;
  // A session that just ended should appear right away, so render per request.
  await connection();

  if (!hasSupabaseEnv()) {
    return (
      <p className="muted" role="status">
        This page isn&apos;t connected to a database on this deployment yet.
      </p>
    );
  }

  const campaign = await loadCampaign(id);
  if (!campaign) notFound();

  const past = await loadPastSessions(new Date(), { campaignId: campaign.id });

  return (
    <>
      <header className="board-header">
        <h1>{campaign.name}</h1>
        <p>
          <Link href={`/?campaign=${campaign.id}`}>Upcoming sessions</Link>
        </p>
      </header>
      {(campaign.start_min_level != null || campaign.start_max_level != null) && (
        <p className="muted">
          {startingLevel(campaign.start_min_level, campaign.start_max_level)}
        </p>
      )}
      {campaign.description?.trim() && (
        <section>
          <h2>Description</h2>
          <p className="campaign-description">{campaign.description}</p>
        </section>
      )}
      <h2>Past sessions</h2>
      {past.length === 0 ? (
        <p className="muted">No past sessions yet.</p>
      ) : (
        <div className="session-list">
          {past.map((s, i) => (
            // The newest recap starts open; older ones stay folded so the
            // list is quick to scan on a phone.
            <PastSessionCard key={s.id} session={s} showCampaign={false} open={i === 0} />
          ))}
        </div>
      )}
    </>
  );
}

// "Starts at level 3", "Starts at levels 3–5", "Starts at up to level 5".
function startingLevel(min: number | null, max: number | null): string {
  if (min != null && max != null && min !== max) return `Starts at levels ${min}–${max}`;
  if (min != null) return `Starts at level ${min}`;
  return `Starts at up to level ${max}`;
}

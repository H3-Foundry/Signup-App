// Public session board: upcoming sessions, seats left and rosters.
// Readable without signing in; signed-in players can sign up and cancel here.
import Link from "next/link";
import { connection } from "next/server";
import { Suspense } from "react";
import { loadBoard, type BoardSession } from "@/lib/board/data";
import { panelFor } from "@/lib/board/panel";
import { loadViewer, type Viewer } from "@/lib/board/viewer";
import { createClient } from "@/lib/supabase/server";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { ScrollToCard } from "./ScrollToCard";
import { SessionCard } from "./SessionCard";

type SearchParams = Promise<{ [key: string]: string | string[] | undefined }>;

export default function Home({ searchParams }: { searchParams: SearchParams }) {
  return (
    <main className="page">
      <header className="board-header">
        <h1>Upcoming sessions</h1>
        <p>
          <Link href="/profile">Your profile</Link>
        </p>
      </header>
      <Suspense fallback={<p className="muted">Loading sessions…</p>}>
        <BoardContent searchParams={searchParams} />
      </Suspense>
    </main>
  );
}

async function BoardContent({ searchParams }: { searchParams: SearchParams }) {
  const params = await searchParams;
  // Seat counts must be current, so this always renders at request time.
  await connection();

  if (!hasSupabaseEnv()) {
    return (
      <p className="muted" role="status">
        The session board isn&apos;t connected to a database on this deployment yet.
      </p>
    );
  }

  const now = new Date();
  const { sessions, rosters } = await loadBoard(now);
  if (sessions.length === 0) {
    return <p className="muted">No upcoming sessions yet. Check back soon.</p>;
  }

  // Signed in: also load the player's characters and signups, to show a
  // signup form or a cancel button on each card.
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data: auth } = await supabase.auth.getClaims();
  const userId = typeof auth?.claims?.sub === "string" ? auth.claims.sub : null;
  const viewer: Viewer | null = userId
    ? await loadViewer(supabase, userId, sessions.map((s) => s.id))
    : null;

  const campaigns = uniqueCampaigns(sessions);
  const requested = typeof params.campaign === "string" ? params.campaign : undefined;
  const selected = campaigns.find((c) => c.id === requested);
  const shown = selected ? sessions.filter((s) => s.campaign_id === selected.id) : sessions;

  return (
    <>
      {campaigns.length > 1 ? (
        <nav aria-label="Filter by campaign" className="campaign-filter">
          <Link href="/" className={`chip${selected ? "" : " chip-active"}`} aria-current={selected ? undefined : "page"}>
            All
          </Link>
          {campaigns.map((c) => (
            <Link
              key={c.id}
              href={`/?campaign=${c.id}`}
              className={`chip${selected?.id === c.id ? " chip-active" : ""}`}
              aria-current={selected?.id === c.id ? "page" : undefined}
            >
              {c.name}
            </Link>
          ))}
        </nav>
      ) : null}

      {requested && !selected ? (
        <p className="muted" role="status">
          That campaign has no upcoming sessions, so all sessions are shown.
        </p>
      ) : null}

      <ScrollToCard />
      <div className="session-list">
        {shown.map((s) => (
          <SessionCard
            key={s.id}
            session={s}
            roster={rosters.get(s.id) ?? []}
            panel={panelFor(s, sessions, viewer, now)}
          />
        ))}
      </div>
    </>
  );
}

function uniqueCampaigns(sessions: BoardSession[]) {
  const byId = new Map<string, string>();
  for (const s of sessions) byId.set(s.campaign_id, s.campaign_name);
  return [...byId].map(([id, name]) => ({ id, name })).sort((a, b) => a.name.localeCompare(b.name));
}

// One upcoming session on its own: the same card as on the board, with the
// signup, waitlist and cancel buttons. Discord messages link here, so a player
// lands on the session the message is about. Public, like the board; signing
// in from here comes back here.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { connection } from "next/server";
import { Suspense } from "react";
import { loadBoard } from "@/lib/board/data";
import { panelFor } from "@/lib/board/panel";
import { isSessionId } from "@/lib/board/return-to";
import { loadViewer } from "@/lib/board/viewer";
import { SESSION_PAGE } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { loadTimeFormat } from "@/lib/time/format-pref";
import { SessionCard } from "../../SessionCard";
import { PageMain } from "../../PageMain";

export const metadata: Metadata = { title: "Session · D&D Session Signup" };

export default function SessionPage({ params }: PageProps<"/sessions/[id]">) {
  return (
    <PageMain>
      <Suspense fallback={<p className="muted">Loading session…</p>}>
        <SessionContent params={params} />
      </Suspense>
      <p>
        <Link href="/">← All upcoming sessions</Link>
      </p>
    </PageMain>
  );
}

async function SessionContent({ params }: { params: PageProps<"/sessions/[id]">["params"] }) {
  const { id } = await params;
  // Seat counts and offers must be current, so this renders per request.
  await connection();

  if (!hasSupabaseEnv()) {
    return (
      <p className="muted" role="status">
        This page isn&apos;t connected to a database on this deployment yet.
      </p>
    );
  }
  if (!isSessionId(id)) notFound();

  const now = new Date();
  // The whole board, not just this session: the card also has to know about a
  // seat the player holds in another session at the same time.
  const { sessions, rosters } = await loadBoard(now);
  const session = sessions.find((s) => s.id === id.toLowerCase());
  if (!session) {
    return (
      <>
        <h1>{SESSION_PAGE.goneTitle}</h1>
        <p className="muted">{SESSION_PAGE.gone}</p>
      </>
    );
  }

  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data: auth } = await supabase.auth.getClaims();
  const userId = typeof auth?.claims?.sub === "string" ? auth.claims.sub : null;
  const [viewer, timeFormat] = await Promise.all([
    userId ? loadViewer(supabase, userId, sessions.map((s) => s.id)) : null,
    loadTimeFormat(supabase, userId),
  ]);
  const roster = rosters.get(session.id) ?? [];

  return (
    <SessionCard
      session={session}
      roster={roster}
      panel={panelFor(session, sessions, viewer, now, roster, timeFormat)}
      timeFormat={timeFormat}
      ownPage
    />
  );
}

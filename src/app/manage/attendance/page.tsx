// Games that are over and have no attendance yet: the ones this user runs, or
// all of them for admins.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { formatSessionTime } from "@/lib/board/format";
import { loadUnmarkedGames } from "@/lib/manage/attendance";
import { ATTENDANCE } from "@/lib/messages";
import { CampaignTabs } from "../CampaignTabs";
import { CreatedNote } from "../CreatedNote";
import { managerGate } from "../gate";
import { PageMain } from "../../PageMain";

export const metadata: Metadata = { title: "Attendance to mark · D&D Session Signup" };

export default function UnmarkedAttendancePage({ searchParams }: PageProps<"/manage/attendance">) {
  return (
    <PageMain>
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Manage campaigns</h1>
      <Suspense fallback={<p className="muted">Loading games…</p>}>
        <UnmarkedAttendance searchParams={searchParams} />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/">← Session board</Link>
      </p>
    </PageMain>
  );
}

async function UnmarkedAttendance({ searchParams }: Pick<PageProps<"/manage/attendance">, "searchParams">) {
  const { cancelled } = await searchParams;
  const gate = await managerGate("/manage/attendance");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  const games = await loadUnmarkedGames(supabase);

  return (
    <>
      <CampaignTabs tab="attendance" unmarked={games} />
      {cancelled === "1" && <CreatedNote>{ATTENDANCE.markedCancelled}</CreatedNote>}
      {!games?.length ? (
        <p className="muted">{ATTENDANCE.nothingToMark}</p>
      ) : (
        <ul className="manage-list">
          {games.map((g) => (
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
      )}
    </>
  );
}

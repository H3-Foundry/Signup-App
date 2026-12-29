// Shared by the two Bans pages: the heading and the Players / Characters tabs.
import Link from "next/link";
import { Suspense } from "react";
import { PageMain } from "../../PageMain";

export function BansFrame({ tab, children }: { tab: "players" | "characters"; children: React.ReactNode }) {
  return (
    <PageMain>
      <h1>Bans</h1>
      <ul className="manage-tabs" aria-label="Bans">
        <li>
          <Link href="/manage/bans" aria-current={tab === "players" ? "page" : undefined}>
            Players
          </Link>
        </li>
        <li>
          <Link href="/manage/bans/characters" aria-current={tab === "characters" ? "page" : undefined}>
            Characters
          </Link>
        </li>
      </ul>
      <Suspense fallback={<p className="muted">Loading…</p>}>{children}</Suspense>
    </PageMain>
  );
}

// "Dec 28, 2026", in the group's own time zone.
export function banDate(at: string): string {
  return new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeZone: "America/Chicago" }).format(new Date(at));
}

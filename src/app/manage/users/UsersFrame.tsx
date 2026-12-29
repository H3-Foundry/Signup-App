// Shared by the two Users pages: the heading and the Users / Archived tabs.
import Link from "next/link";
import { Suspense } from "react";
import { PageMain } from "../../PageMain";

export function UsersFrame({ tab, children }: { tab: "users" | "archived"; children: React.ReactNode }) {
  return (
    <PageMain>
      <h1>Users</h1>
      <ul className="manage-tabs" aria-label="Users">
        <li>
          <Link href="/manage/users" aria-current={tab === "users" ? "page" : undefined}>
            Current
          </Link>
        </li>
        <li>
          <Link href="/manage/users/archived" aria-current={tab === "archived" ? "page" : undefined}>
            Archived
          </Link>
        </li>
      </ul>
      <Suspense fallback={<p className="muted">Loading people…</p>}>{children}</Suspense>
    </PageMain>
  );
}

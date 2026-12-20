"use client";

// Tabs across the Manage area: Campaigns for every DM and admin, plus Venues
// and Roles for admins. A Client Component only because the current URL
// (usePathname) is known in the browser.
import Link from "next/link";
import { usePathname } from "next/navigation";

type Tab = "campaigns" | "venues" | "roles";

function current(path: string): Tab {
  if (path.startsWith("/manage/venues")) return "venues";
  if (path.startsWith("/manage/roles")) return "roles";
  return "campaigns"; // /manage, campaign pages, session pages
}

export function ManageTabLinks({ isAdmin }: { isAdmin: boolean }) {
  const active = current(usePathname());
  // A DM has only one tab, so show none.
  if (!isAdmin) return null;
  const tab = (key: Tab, href: string, label: string) => (
    <li>
      <Link href={href} aria-current={active === key ? "page" : undefined}>
        {label}
      </Link>
    </li>
  );
  return (
    <ul className="manage-tabs">
      {tab("campaigns", "/manage", "Campaigns")}
      {tab("venues", "/manage/venues", "Venues")}
      {tab("roles", "/manage/roles", "Roles")}
    </ul>
  );
}

"use client";

// Tabs across the Manage area for admins: Campaigns, Venues, Tables, Users. A Client Component only because the current URL
// (usePathname) is known in the browser.
import Link from "next/link";
import { usePathname } from "next/navigation";

type Tab = "campaigns" | "venues" | "tables" | "users";

function current(path: string): Tab {
  if (path.startsWith("/manage/venues")) return "venues";
  if (path.startsWith("/manage/tables")) return "tables";
  if (path.startsWith("/manage/users") || path.startsWith("/manage/roles")) return "users";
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
      {tab("tables", "/manage/tables", "Tables")}
      {tab("users", "/manage/users", "Users")}
    </ul>
  );
}

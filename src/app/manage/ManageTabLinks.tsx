"use client";

// Tabs across the Manage area (DMs: Campaigns and Bans; admins: also Venues,
// Tables, Users and Status). A Client Component only because the current URL (usePathname)
// is known in the browser.
import Link from "next/link";
import { usePathname } from "next/navigation";

type Tab = "campaigns" | "venues" | "tables" | "users" | "bans" | "status";

function current(path: string): Tab {
  if (path.startsWith("/manage/venues")) return "venues";
  if (path.startsWith("/manage/tables")) return "tables";
  if (path.startsWith("/manage/users") || path.startsWith("/manage/roles")) return "users";
  if (path.startsWith("/manage/bans")) return "bans";
  if (path.startsWith("/manage/status")) return "status";
  return "campaigns"; // /manage, campaign pages, session pages
}

export function ManageTabLinks({ isAdmin, bans }: { isAdmin: boolean; bans: boolean }) {
  const active = current(usePathname());
  // One tab alone says nothing.
  if (!isAdmin && !bans) return null;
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
      {isAdmin && tab("venues", "/manage/venues", "Venues")}
      {isAdmin && tab("tables", "/manage/tables", "Tables")}
      {isAdmin && tab("users", "/manage/users", "Users")}
      {bans && tab("bans", "/manage/bans", "Bans")}
      {isAdmin && tab("status", "/manage/status", "Status")}
    </ul>
  );
}

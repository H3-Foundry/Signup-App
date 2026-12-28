"use client";

// The navigation links, marking the current section. A Client Component only
// because the current URL (usePathname) is known in the browser.
import Link from "next/link";
import { usePathname } from "next/navigation";
import type { NoteCounts } from "@/lib/manage/notes";

type Section = "sessions" | "profile" | "messages" | "manage";

function section(path: string): Section | null {
  if (path === "/" || path.startsWith("/campaigns")) return "sessions";
  if (path.startsWith("/profile")) return "profile";
  if (path.startsWith("/messages")) return "messages";
  if (path.startsWith("/manage")) return "manage";
  return null;
}

// The number of messages not archived, bold when any are unread.
function MessagesLabel({ total, unread }: NoteCounts) {
  if (total === 0) return "Messages";
  return (
    <>
      Messages
      <span className={unread > 0 ? "nav-count has-unread" : "nav-count"}>({total})</span>
      {unread > 0 && <span className="visually-hidden">, {unread} unread</span>}
    </>
  );
}

export function NavLinks({
  signedIn,
  showManage,
  messages = null,
}: {
  signedIn: boolean;
  showManage: boolean;
  messages?: NoteCounts | null; // null = no Messages tab
}) {
  const current = section(usePathname());
  const item = (key: Section, href: string, label: React.ReactNode) => (
    <li>
      <Link href={href} aria-current={current === key ? "page" : undefined}>
        {label}
      </Link>
    </li>
  );
  return (
    <ul className="site-nav-links">
      {item("sessions", "/", "Sessions")}
      {item("profile", "/profile", "Profile")}
      {messages && item("messages", "/messages", <MessagesLabel {...messages} />)}
      {showManage && item("manage", "/manage", "Manage")}
      {!signedIn && (
        <li className="site-nav-signin">
          <Link href="/login">Sign in</Link>
        </li>
      )}
    </ul>
  );
}

"use client";

// The navigation links, marking the current section. A Client Component only
// because the current URL (usePathname) is known in the browser.
import Link from "next/link";
import { usePathname } from "next/navigation";

function section(path: string): "sessions" | "profile" | "manage" | null {
  if (path === "/" || path.startsWith("/campaigns")) return "sessions";
  if (path.startsWith("/profile")) return "profile";
  if (path.startsWith("/manage")) return "manage";
  return null;
}

export function NavLinks({ signedIn, showManage }: { signedIn: boolean; showManage: boolean }) {
  const current = section(usePathname());
  const item = (key: "sessions" | "profile" | "manage", href: string, label: string) => (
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
      {showManage && item("manage", "/manage", "Manage")}
      {!signedIn && (
        <li className="site-nav-signin">
          <Link href="/login">Sign in</Link>
        </li>
      )}
    </ul>
  );
}

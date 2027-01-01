// Shared by the three profile pages: the heading, the tabs, and the check that
// somebody is signed in.
import Link from "next/link";
import { connection } from "next/server";
import { Suspense } from "react";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { signedInClient } from "@/lib/supabase/server";
import { PageMain } from "../PageMain";

const TABS = [
  { key: "profile", href: "/profile", label: "Profile" },
  { key: "characters", href: "/profile/characters", label: "My characters" },
  { key: "notifications", href: "/profile/notifications", label: "My notifications" },
] as const;

export function ProfileFrame({ tab, children }: { tab: (typeof TABS)[number]["key"]; children: React.ReactNode }) {
  return (
    <PageMain>
      <p>
        <Link href="/">← Session board</Link>
      </p>
      <h1>Your profile</h1>
      <ul className="manage-tabs profile-tabs" aria-label="Your profile">
        {TABS.map((t) => (
          <li key={t.key}>
            <Link href={t.href} aria-current={tab === t.key ? "page" : undefined}>
              {t.label}
            </Link>
          </li>
        ))}
      </ul>
      <Suspense fallback={<p className="muted">Loading your profile…</p>}>{children}</Suspense>
      <p className="bottom-nav">
        <Link href="/">← Session board</Link>
      </p>
    </PageMain>
  );
}

// The signed-in player, or what to show instead. next: where to come back to
// after signing in.
export async function profileGate(next: string) {
  // Always render per request. Without this, a build with no Supabase env vars
  // would prerender the "not connected" notice as a static page.
  await connection();

  if (!hasSupabaseEnv()) {
    const node = (
      <p className="muted" role="status">
        Sign-in isn&apos;t connected to a database on this deployment yet.
      </p>
    );
    return { ok: false as const, node };
  }

  const { supabase, userId } = await signedInClient();
  if (!userId) {
    const node = (
      <>
        <p>Sign in to manage your profile and characters.</p>
        <p>
          <Link href={`/login?next=${encodeURIComponent(next)}`} className="btn">Sign in with Discord</Link>
        </p>
      </>
    );
    return { ok: false as const, node };
  }
  return { ok: true as const, supabase, userId };
}

export function ProfileMissing() {
  return (
    <p role="alert" className="error">
      Signed in, but no profile row was found. The signup trigger may not have run.
    </p>
  );
}

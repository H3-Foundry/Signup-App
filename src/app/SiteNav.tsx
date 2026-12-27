// Site-wide navigation bar at the top of every page. Server Component: reads
// the login and role to decide which links to show. The links only help
// people find pages; each page and the database still check who may do what.
import Link from "next/link";
import { createClient } from "@/lib/supabase/server";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { countNotes } from "@/lib/manage/notes";
import { NavLinks } from "./NavLinks";

// Shown while the login is being read, and as the prerendered shell: only the
// links everyone gets, with no active-page marker (that needs the URL).
export function SiteNavFallback() {
  return (
    <ul className="site-nav-links">
      <li>
        <Link href="/">Sessions</Link>
      </li>
      <li>
        <Link href="/profile">Profile</Link>
      </li>
    </ul>
  );
}

export async function SiteNav() {
  if (!hasSupabaseEnv()) return <NavLinks signedIn={false} showManage={false} />;
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = typeof data?.claims?.sub === "string" ? data.claims.sub : null;
  if (!userId) return <NavLinks signedIn={false} showManage={false} />;

  const { data: profile } = await supabase
    .from("profiles")
    .select("role")
    .eq("id", userId)
    .maybeSingle<{ role: string }>();
  const showManage = profile?.role === "dm" || profile?.role === "admin";
  const messages = showManage ? await countNotes(supabase) : null;
  return <NavLinks signedIn showManage={showManage} messages={messages} />;
}

// Shared frame for the Manage area: a row of tabs above each page. The tabs
// only help DMs and admins move between pages; each page and the database still check
// who may do what.
import { Suspense } from "react";
import { createClient } from "@/lib/supabase/server";
import { bansAvailable } from "@/lib/manage/bans";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { ManageTabLinks } from "./ManageTabLinks";

async function ManageTabs() {
  if (!hasSupabaseEnv()) return null;
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = typeof data?.claims?.sub === "string" ? data.claims.sub : null;
  if (!userId) return null;
  const { data: profile } = await supabase
    .from("profiles")
    .select("role")
    .eq("id", userId)
    .maybeSingle<{ role: string }>();
  if (profile?.role !== "admin" && profile?.role !== "dm") return null;
  return <ManageTabLinks isAdmin={profile.role === "admin"} bans={await bansAvailable(supabase)} />;
}

export default function ManageLayout({ children }: { children: React.ReactNode }) {
  return (
    <>
      <nav className="manage-tabs-nav" aria-label="Manage">
        <Suspense fallback={null}>
          <ManageTabs />
        </Suspense>
      </nav>
      {children}
    </>
  );
}

// Shared start of every DM/admin page: checks the deployment has a database,
// the visitor is signed in, and loads their role. Returns either the pieces
// the page needs or a message to show instead. Hiding pages from players is
// only for tidiness: the database refuses their changes regardless.
import Link from "next/link";
import type { SupabaseClient } from "@supabase/supabase-js";
import { connection } from "next/server";
import { loadManager, type Manager } from "@/lib/manage/data";
import { hasSupabaseEnv } from "@/lib/supabase/env";
import { createClient } from "@/lib/supabase/server";

export type Gate =
  | { ok: true; supabase: SupabaseClient; manager: Manager }
  | { ok: false; node: React.ReactNode };

export async function managerGate(
  next: string,
  signInText = "Sign in to manage campaigns.",
): Promise<Gate> {
  // Per request: who is signed in decides everything on these pages.
  await connection();

  if (!hasSupabaseEnv()) {
    return {
      ok: false,
      node: (
        <p className="muted" role="status">
          This page isn&apos;t connected to a database on this deployment yet.
        </p>
      ),
    };
  }

  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;
  if (typeof userId !== "string") {
    return {
      ok: false,
      node: (
        <>
          <p>{signInText}</p>
          <p>
            <Link href={`/login?next=${encodeURIComponent(next)}`} className="btn">
              Sign in with Discord
            </Link>
          </p>
        </>
      ),
    };
  }

  const manager = await loadManager(supabase, userId);
  if (manager.role === "player") {
    return {
      ok: false,
      node: (
        <p className="muted">
          This page is for DMs and admins. If you run a campaign, ask an admin to give you
          the DM role.
        </p>
      ),
    };
  }
  return { ok: true, supabase, manager };
}

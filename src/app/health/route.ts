// For a checker outside the app (such as UptimeRobot): 200 "ok" while the site
// and the database answer and alerts can go out, else 503. Public, so it never
// says what is wrong; admins see that under Manage > Status.
import { connection } from "next/server";
import { hasSupabaseEnv, supabaseEnv } from "@/lib/supabase/env";

const TIMEOUT_MS = 8000;

async function isAlive(): Promise<boolean> {
  if (!hasSupabaseEnv()) return false;
  const { url, key } = supabaseEnv();
  try {
    const res = await fetch(`${url}/rest/v1/rpc/app_alive`, {
      method: "POST",
      headers: { apikey: key, "Content-Type": "application/json" },
      body: "{}",
      cache: "no-store",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    const answer: unknown = await res.json();
    // A database without the migration (20261230070000) does answer.
    if (res.status === 404) return (answer as { code?: string })?.code === "PGRST202";
    if (!res.ok) console.error("Health check: the database answered", res.status);
    return res.ok && answer === true;
  } catch (e) {
    console.error("Health check failed:", e instanceof Error ? e.message : e);
    return false;
  }
}

export async function GET() {
  await connection();
  const ok = await isAlive();
  return new Response(ok ? "ok" : "problem", {
    status: ok ? 200 : 503,
    headers: { "Cache-Control": "no-store" },
  });
}

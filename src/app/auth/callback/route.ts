// Supabase sends the browser here after Discord sign-in, with a one-time
// ?code=. We swap it for a session (stored in cookies) and move on.
import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { safeNextPath } from "@/lib/safe-next";

export async function GET(request: NextRequest) {
  const { searchParams } = request.nextUrl;
  const code = searchParams.get("code");
  const next = safeNextPath(searchParams.get("next"));

  if (code) {
    const supabase = await createClient();
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) {
      return NextResponse.redirect(new URL(next, request.url));
    }
    console.error("exchangeCodeForSession failed:", error.message);
  }

  // No code (e.g. the player pressed Cancel on Discord) or the exchange failed.
  const errorUrl = new URL("/auth/error", request.url);
  const reason = searchParams.get("error_description");
  if (reason) errorUrl.searchParams.set("reason", reason);
  return NextResponse.redirect(errorUrl);
}

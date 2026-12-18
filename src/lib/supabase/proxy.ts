// Refreshes the Supabase session on every request (called from src/proxy.ts).
// Follows Supabase's Next.js server-side auth guide. It never redirects:
// the session board, rosters and recaps are public, so pages decide for
// themselves whether they need a signed-in user.
import { createServerClient } from "@supabase/ssr";
import { NextResponse, type NextRequest } from "next/server";
import { hasSupabaseEnv, supabaseEnv } from "./env";

export async function updateSession(request: NextRequest) {
  let response = NextResponse.next({ request });

  // No Supabase configured for this deployment: serve public pages anyway.
  // Sign-in pages still report the missing settings when used.
  if (!hasSupabaseEnv()) {
    console.warn("Supabase env vars missing; skipping session refresh.");
    return response;
  }
  const { url, key } = supabaseEnv();

  const supabase = createServerClient(url, key, {
    cookies: {
      getAll() {
        return request.cookies.getAll();
      },
      setAll(cookiesToSet, headers) {
        // Pass refreshed tokens to the page being rendered...
        cookiesToSet.forEach(({ name, value }) => request.cookies.set(name, value));
        response = NextResponse.next({ request });
        // ...and back to the browser.
        cookiesToSet.forEach(({ name, value, options }) =>
          response.cookies.set(name, value, options),
        );
        // Cache-Control etc., so no CDN caches a response carrying a session.
        Object.entries(headers).forEach(([k, v]) => response.headers.set(k, v));
      },
    },
  });

  // Don't put code between creating the client and this call. getClaims()
  // verifies the token and refreshes it if it has expired.
  await supabase.auth.getClaims();

  // Return this exact response object, or refreshed cookies are lost and the
  // user is signed out on the next request.
  return response;
}

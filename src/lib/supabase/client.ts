// Supabase client for the browser (Client Components). @supabase/ssr keeps the
// session in cookies and always uses the PKCE flow, so the server can read it.
import { createBrowserClient } from "@supabase/ssr";
import { supabaseEnv } from "./env";

export function createClient() {
  const { url, key } = supabaseEnv();
  return createBrowserClient(url, key);
}

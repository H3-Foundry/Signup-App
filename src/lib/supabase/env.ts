// Reads the two public Supabase settings. Both are safe in client code: the
// URL is public and the publishable key only grants what row-level security
// allows. They are inlined at build time, so a missing value means the Vercel
// environment variables weren't set before this deployment was built.
export function supabaseEnv() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
  if (!url || !key) {
    throw new Error(
      "Missing NEXT_PUBLIC_SUPABASE_URL or NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY. " +
        "Set them in .env.local (local) or Vercel's environment variables, then rebuild.",
    );
  }
  return { url, key };
}

// The production Supabase project. Its ref isn't secret: it's part of the URL
// every visitor's browser already gets.
const PRODUCTION_REF = "vwzxekpkmwcmcbqmknvq";

// True unless this build uses the production database, so previews, the tester
// address and local runs all count as test sites. It asks which database it is,
// not which Vercel environment, because the data is what makes it a test.
export function isTestSite(): boolean {
  return !process.env.NEXT_PUBLIC_SUPABASE_URL?.includes(PRODUCTION_REF);
}

// True when both public Supabase settings are present. The proxy uses this to
// skip session refresh instead of failing every request on a deployment that
// has no Supabase project configured yet (e.g. production before prod exists).
export function hasSupabaseEnv(): boolean {
  return Boolean(
    process.env.NEXT_PUBLIC_SUPABASE_URL && process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
  );
}

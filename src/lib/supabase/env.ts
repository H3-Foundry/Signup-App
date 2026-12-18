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

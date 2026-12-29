// The page to go to after signing in: always a path on this site, otherwise
// the profile page. Read the way the browser will read it, and returned in
// that normalized form, so what is checked is what gets used.
export function safeNextPath(next: string | null | undefined): string {
  const fallback = "/profile";
  if (!next?.startsWith("/")) return fallback;
  const base = "http://site.invalid";
  let url: URL;
  try {
    url = new URL(next, base);
  } catch {
    return fallback;
  }
  if (url.origin !== base || url.pathname.startsWith("//")) return fallback;
  return url.pathname + url.search + url.hash;
}

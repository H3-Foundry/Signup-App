// Only allow redirects to a path on this site. Rejects full URLs and
// protocol-relative ones like "//evil.example", which would be an open redirect.
export function safeNextPath(next: string | null | undefined): string {
  if (!next || !next.startsWith("/") || next.startsWith("//") || next.startsWith("/\\")) {
    return "/account";
  }
  return next;
}

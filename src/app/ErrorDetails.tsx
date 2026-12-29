"use client";

// What error.tsx and global-error.tsx show. Uses nothing that could fail too:
// no database, no login.
import { ERROR_PAGE } from "@/lib/messages";

export type ErrorPageProps = { error: unknown; retry: () => void };

export function ErrorDetails({ error, retry }: ErrorPageProps) {
  // Next.js gives errors from the server a code that is also in the server
  // log. The message itself is never shown.
  const code = error instanceof Error && "digest" in error ? String(error.digest) : null;
  return (
    <main className="page">
      <h1>{ERROR_PAGE.title}</h1>
      <p role="alert">{ERROR_PAGE.broken}</p>
      <div className="button-row">
        <button type="button" className="btn" onClick={() => retry()}>
          {ERROR_PAGE.retry}
        </button>
        {/* A plain link on purpose: it loads the site afresh, also when the
            page that broke is the session board itself. */}
        {/* eslint-disable-next-line @next/next/no-html-link-for-pages */}
        <a href="/" className="btn btn-secondary">
          {ERROR_PAGE.home}
        </a>
      </div>
      {code && <p className="muted hint">{ERROR_PAGE.reference(code)}</p>}
    </main>
  );
}

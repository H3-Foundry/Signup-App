import Link from "next/link";
import { Suspense } from "react";

async function Reason({ searchParams }: { searchParams: Promise<{ reason?: string }> }) {
  const { reason } = await searchParams;
  return reason ? <p className="muted">Details: {reason}</p> : null;
}

export default function AuthErrorPage({
  searchParams,
}: {
  searchParams: Promise<{ reason?: string }>;
}) {
  return (
    <main className="page">
      <h1>Sign-in didn&apos;t finish</h1>
      <p>Discord sign-in was cancelled or failed. Please try again.</p>
      <Suspense>
        <Reason searchParams={searchParams} />
      </Suspense>
      <p>
        <Link href="/login">Back to sign in</Link>
      </p>
    </main>
  );
}

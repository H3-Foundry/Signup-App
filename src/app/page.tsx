// Placeholder home page. The public session board replaces this later.
import Link from "next/link";

export default function Home() {
  return (
    <main className="page">
      <h1>D&amp;D Session Signup</h1>
      <p>The session board is coming soon.</p>
      <p>
        <Link href="/account">Your account</Link> · <Link href="/login">Sign in</Link>
      </p>
    </main>
  );
}

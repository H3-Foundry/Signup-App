import type { Metadata } from "next";
import LoginButton from "./LoginButton";

export const metadata: Metadata = { title: "Sign in · D&D Session Signup" };

export default function LoginPage() {
  return (
    <main className="page">
      <h1>Sign in</h1>
      <p>Use your Discord account to sign up for sessions.</p>
      <LoginButton />
    </main>
  );
}

import type { Metadata } from "next";
import LoginButton from "./LoginButton";
import { PageMain } from "../PageMain";

export const metadata: Metadata = { title: "Sign in · D&D Session Signup" };

export default function LoginPage() {
  return (
    <PageMain>
      <h1>Sign in</h1>
      <p>Use your Discord account to sign up for sessions.</p>
      <LoginButton />
      {/* Discord's login opens in the browser, which doesn't share the Discord
          app's sign-in. Handing it to the app isn't supported for websites. */}
      <p className="muted hint">
        On a phone? Discord will ask for your email (or phone) and password once, because your browser
        isn&apos;t signed in to the Discord app. After that it&apos;s one tap.
      </p>
    </PageMain>
  );
}

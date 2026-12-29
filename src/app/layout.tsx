import type { Metadata, Viewport } from "next";
import { Suspense } from "react";
import { RefreshOnBack } from "./RefreshOnBack";
import { SiteNav, SiteNavFallback } from "./SiteNav";
import { TEST_SITE } from "@/lib/messages";
import { isTestSite } from "@/lib/supabase/env";
import "./globals.css";

export const metadata: Metadata = {
  title: "D&D Session Signup",
  description: "Reserve a seat at the weekly Sunday D&D games.",
};

export const viewport: Viewport = {
  width: "device-width",
  initialScale: 1,
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body>
        <RefreshOnBack />
        {isTestSite() && <p className="test-banner">{TEST_SITE}</p>}
        <nav className="site-nav" aria-label="Main">
          <Suspense fallback={<SiteNavFallback />}>
            <SiteNav />
          </Suspense>
        </nav>
        {children}
      </body>
    </html>
  );
}

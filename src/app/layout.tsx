import type { Metadata, Viewport } from "next";
import { Suspense } from "react";
import { SiteNav, SiteNavFallback } from "./SiteNav";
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

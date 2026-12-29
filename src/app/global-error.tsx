"use client";

// Shown when the frame around the pages (layout.tsx) breaks. It replaces that
// frame, so it brings its own <html>, title and styles.
import { ErrorDetails, type ErrorPageProps } from "./ErrorDetails";
import "./globals.css";

export default function GlobalError(props: ErrorPageProps) {
  return (
    <html lang="en">
      <body>
        <title>D&amp;D Session Signup</title>
        <ErrorDetails {...props} />
      </body>
    </html>
  );
}

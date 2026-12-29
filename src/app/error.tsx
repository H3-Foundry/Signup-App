"use client";

// Shown when a page breaks, for example because the database can't be
// reached. The navigation bar stays.
import { ErrorDetails, type ErrorPageProps } from "./ErrorDetails";

export default function ErrorPage(props: ErrorPageProps) {
  return <ErrorDetails {...props} />;
}

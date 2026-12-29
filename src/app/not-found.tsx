// Shown for an address that doesn't exist, and when a page calls notFound()
// (for example a campaign that was removed). Reads nothing from the database.
import type { Metadata } from "next";
import Link from "next/link";
import { ERROR_PAGE } from "@/lib/messages";
import { PageMain } from "./PageMain";

export const metadata: Metadata = { title: "Page not found · D&D Session Signup" };

export default function NotFound() {
  return (
    <PageMain>
      <h1>{ERROR_PAGE.title}</h1>
      <p>{ERROR_PAGE.notFound}</p>
      <p>
        <Link href="/" className="btn">
          {ERROR_PAGE.home}
        </Link>
      </p>
    </PageMain>
  );
}

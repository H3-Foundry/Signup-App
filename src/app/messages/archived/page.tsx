import type { Metadata } from "next";
import { MessagesPage } from "../MessagesPage";

export const metadata: Metadata = { title: "Archived messages · D&D Session Signup" };

export default function ArchivedPage() {
  return <MessagesPage archived />;
}

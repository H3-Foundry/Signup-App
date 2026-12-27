// Messages: the notes players left when signing up, for the DMs who run
// those sessions and for admins.
import type { Metadata } from "next";
import { MessagesPage } from "./MessagesPage";

export const metadata: Metadata = { title: "Messages · D&D Session Signup" };

export default function InboxPage() {
  return <MessagesPage archived={false} />;
}

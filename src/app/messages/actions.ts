"use server";

// Changes on the Messages page. The database functions check that the caller
// may read each note, and only ever change the caller's own list.
import { refresh } from "next/cache";
import { DB_NOTES, NOTES } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

export async function markNotesRead(ids: string[]): Promise<void> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("mark_signup_notes_read", { p_note_ids: ids });
  // Not worth interrupting the reader: they stay unread until the next visit.
  if (error) console.error("Couldn't mark messages read:", error.message);
  else refresh(); // the number on the tab
}

// Returns an error message, or null when it worked.
export async function archiveNote(_prev: string | null, formData: FormData): Promise<string | null> {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  if (!data?.claims?.sub) return NOTES.signedOut;

  const { error } = await supabase.rpc("archive_signup_note", {
    p_note_id: formData.get("id"),
    p_archived: formData.get("archive") === "yes",
  });
  if (error) return DB_NOTES[error.message] ?? `${NOTES.saveFailed}: ${error.message}`;
  refresh();
  return null;
}

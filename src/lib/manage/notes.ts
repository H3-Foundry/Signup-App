// The notes players leave when they sign up, for the Messages page and the
// number on its tab. The database functions return only notes from sessions
// the signed-in user manages; players get none.
import type { SupabaseClient } from "@supabase/supabase-js";

export type SignupNote = {
  id: string;
  body: string;
  sent_at: string;
  unread: boolean;
  player_name: string;
  character_name: string;
  campaign_name: string;
  session_id: string;
  session_title: string;
  starts_at: string;
  venue_timezone: string;
  signup_status: "confirmed" | "waitlist" | "cancelled";
};

export type NoteCounts = { total: number; unread: number };

const NO_SUCH_FUNCTION = "PGRST202";

// Null on a database without the migration (20261227220000): no Messages tab.
// Any other error leaves out the number but never breaks the navigation.
export async function countNotes(supabase: SupabaseClient): Promise<NoteCounts | null> {
  const { data, error } = await supabase.rpc("count_signup_notes").maybeSingle<NoteCounts>();
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) console.error("Couldn't count messages:", error.message);
  return data ?? { total: 0, unread: 0 };
}

// Newest first. Null on a database without the migration.
export async function loadNotes(supabase: SupabaseClient, archived: boolean): Promise<SignupNote[] | null> {
  const { data, error } = await supabase.rpc("list_signup_notes", { p_archived: archived });
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) throw new Error(`Couldn't load messages: ${error.message}`);
  return (data ?? []) as SignupNote[];
}

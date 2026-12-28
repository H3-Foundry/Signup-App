// What's on the Messages page and the number on its tab: the notes players
// leave when they sign up, and new users. The database functions return only
// what the signed-in user may read; players get nothing.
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

// Someone who signed in to the app for the first time.
export type NewUserNotice = {
  id: string;
  player_name: string;
  discord_username: string | null;
  joined_at: string;
  timezone: string;
  unread: boolean;
};

export type NoteCounts = { total: number; unread: number };

const NO_SUCH_FUNCTION = "PGRST202";

// Null on a database without the migration (20261227220000): no Messages tab.
// Any other error leaves out the number but never breaks the navigation.
export async function countNotes(supabase: SupabaseClient): Promise<NoteCounts | null> {
  const [{ data, error }, newUsers] = await Promise.all([
    supabase.rpc("count_signup_notes").maybeSingle<NoteCounts>(),
    supabase.rpc("count_new_user_notices").maybeSingle<NoteCounts>(),
  ]);
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) console.error("Couldn't count messages:", error.message);
  // Without its migration (20261228235500) there are simply no new users to count.
  if (newUsers.error && newUsers.error.code !== NO_SUCH_FUNCTION) {
    console.error("Couldn't count new users:", newUsers.error.message);
  }
  return {
    total: (data?.total ?? 0) + (newUsers.data?.total ?? 0),
    unread: (data?.unread ?? 0) + (newUsers.data?.unread ?? 0),
  };
}

// Newest first. Null on a database without the migration.
export async function loadNotes(supabase: SupabaseClient, archived: boolean): Promise<SignupNote[] | null> {
  const { data, error } = await supabase.rpc("list_signup_notes", { p_archived: archived });
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) throw new Error(`Couldn't load messages: ${error.message}`);
  return (data ?? []) as SignupNote[];
}

// Newest first. Empty on a database without the migration (20261228235500).
export async function loadNewUsers(supabase: SupabaseClient, archived: boolean): Promise<NewUserNotice[]> {
  const { data, error } = await supabase.rpc("list_new_user_notices", { p_archived: archived });
  if (error?.code === NO_SUCH_FUNCTION) return [];
  if (error) throw new Error(`Couldn't load new users: ${error.message}`);
  return (data ?? []) as NewUserNotice[];
}

// Who came to a session, for its manage page, and the games nobody has marked
// yet. The database functions check that the caller manages the session.
import type { SupabaseClient } from "@supabase/supabase-js";

export type AttendancePerson = {
  player_id: string;
  display_name: string;
  character_names: string | null;
  had_seat: boolean;
  came: boolean | null; // null = not marked yet
};

// Null on a database without the attendance migration (20261225120000).
export async function loadAttendance(
  supabase: SupabaseClient,
  sessionId: string,
): Promise<AttendancePerson[] | null> {
  const { data, error } = await supabase.rpc("attendance_list", { p_session_id: sessionId });
  if (error) {
    if (error.code === "PGRST202") return null; // no such function
    throw new Error(`Couldn't load attendance: ${error.message}`);
  }
  return (data ?? []) as AttendancePerson[];
}

// The session's saved sheet, if there is one. guests: how many people came who
// aren't on the site. Null on a database without that column (20270101210000),
// read with "*" because a list that names it would be refused there.
export async function loadAttendanceSheet(
  supabase: SupabaseClient,
  sessionId: string,
): Promise<{ marked: boolean; guests: number | null }> {
  const { data, error } = await supabase
    .from("attendance_sheets")
    .select("*")
    .eq("session_id", sessionId)
    .maybeSingle<{ guests?: number }>();
  if (error?.code === "PGRST205") return { marked: false, guests: null }; // no attendance at all
  if (error) throw new Error(`Couldn't load attendance: ${error.message}`);
  if (data) return { marked: true, guests: data.guests ?? null };
  // No sheet, so ask for the column itself.
  const { error: missing } = await supabase.from("attendance_sheets").select("guests").limit(1);
  if (missing && missing.code !== "42703") throw new Error(`Couldn't load attendance: ${missing.message}`);
  return { marked: false, guests: missing ? null : 0 };
}

export type UnmarkedGame = {
  session_id: string;
  title: string;
  campaign_name: string;
  starts_at: string;
  ends_at: string;
  venue_timezone: string;
  confirmed: number;
  seat_cap: number;
};

// Games that are over and not marked, latest first: the ones this user runs,
// or all of them for admins. Null on a database without the migration (20270101210000).
export async function loadUnmarkedGames(supabase: SupabaseClient): Promise<UnmarkedGame[] | null> {
  const { data, error } = await supabase.rpc("unmarked_games");
  if (error?.code === "PGRST202") return null; // no such function
  if (error) throw new Error(`Couldn't load the games without attendance: ${error.message}`);
  return (data ?? []) as UnmarkedGame[];
}

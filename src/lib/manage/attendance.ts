// Who came to a session, for its manage page. attendance_list() checks that
// the caller manages the session.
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

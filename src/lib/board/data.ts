// Reads the public session board. Uses the session_board and session_roster
// views, which anyone (signed in or not) may read; they expose only public
// columns and hide draft sessions.
import { createClient } from "@/lib/supabase/server";

export type BoardSession = {
  id: string;
  campaign_id: string;
  campaign_name: string;
  campaign_type_label: string;
  title: string;
  starts_at: string;
  ends_at: string;
  venue_name: string;
  venue_timezone: string;
  table_name: string;
  dm_name: string | null;
  min_level: number | null;
  max_level: number | null;
  description: string | null;
  status: "published" | "cancelled";
  seat_cap: number;
  seats_taken: number;
  seats_left: number;
  general_open_at: string | null;
};

export type RosterEntry = {
  session_id: string;
  signup_id: string;
  status: "confirmed" | "waitlist";
  player_name: string;
  character_name: string;
  species: string | null;
  total_level: number | null;
  classes: string | null;
  created_at: string;
  // Place in the waitlist, from 1; null for a confirmed seat.
  waitlist_position: number | null;
};

export type Board = {
  sessions: BoardSession[];
  rosters: Map<string, RosterEntry[]>;
};

// Upcoming sessions: anything that hasn't ended yet, soonest first.
// Cancelled sessions stay visible (marked) so players aren't left guessing.
export async function loadBoard(now: Date): Promise<Board> {
  const supabase = await createClient();

  const { data: sessions, error } = await supabase
    .from("session_board")
    .select(
      "id, campaign_id, campaign_name, campaign_type_label, title, starts_at, ends_at, " +
        "venue_name, venue_timezone, table_name, dm_name, min_level, max_level, " +
        "description, status, seat_cap, seats_taken, seats_left, general_open_at",
    )
    .gt("ends_at", now.toISOString())
    .order("starts_at", { ascending: true })
    .overrideTypes<BoardSession[], { merge: false }>();
  if (error) throw new Error(`Couldn't load sessions: ${error.message}`);

  const rosters = new Map<string, RosterEntry[]>();
  if (sessions.length === 0) return { sessions, rosters };

  const { data: roster, error: rosterError } = await supabase
    .from("session_roster")
    // Every column of this view is public. "*" rather than a list, so the
    // board still loads on a database without waitlist_position yet.
    .select("*")
    .in(
      "session_id",
      sessions.map((s) => s.id),
    )
    .order("created_at", { ascending: true })
    .overrideTypes<RosterEntry[], { merge: false }>();
  if (rosterError) throw new Error(`Couldn't load rosters: ${rosterError.message}`);

  for (const entry of roster) {
    const list = rosters.get(entry.session_id) ?? [];
    list.push(entry);
    rosters.set(entry.session_id, list);
  }
  return { sessions, rosters };
}

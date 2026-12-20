// Venues and their game tables, for the admin venues page. Anyone can read
// these (RLS "public read"); only admins can write them (RLS admin policies).
import type { SupabaseClient } from "@supabase/supabase-js";

export const VENUE_NAME_MAX = 80;
export const VENUE_ADDRESS_MAX = 200;
export const TABLE_NAME_MAX = 40;

// Time zones offered for a venue. Players are in the US; a venue outside this
// list keeps its saved zone (the form adds it as an option).
export const VENUE_TIMEZONES = [
  { value: "America/Chicago", label: "Central (Chicago)" },
  { value: "America/New_York", label: "Eastern (New York)" },
  { value: "America/Denver", label: "Mountain (Denver)" },
  { value: "America/Phoenix", label: "Mountain, no daylight saving (Phoenix)" },
  { value: "America/Los_Angeles", label: "Pacific (Los Angeles)" },
  { value: "America/Anchorage", label: "Alaska (Anchorage)" },
  { value: "Pacific/Honolulu", label: "Hawaii (Honolulu)" },
] as const;

export type AdminTable = { id: string; name: string; sort_order: number };
export type AdminVenue = {
  id: string;
  name: string;
  address: string | null;
  timezone: string;
  has_sessions: boolean;
  tables: AdminTable[];
};

type VenueRow = {
  id: string;
  name: string;
  address: string | null;
  timezone: string;
  game_tables: AdminTable[] | null;
};

export async function loadVenues(supabase: SupabaseClient): Promise<AdminVenue[]> {
  const { data, error } = await supabase
    .from("venues")
    .select("id, name, address, timezone, game_tables(id, name, sort_order)")
    .order("name")
    .overrideTypes<VenueRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load venues: ${error.message}`);
  const venues = data ?? [];

  // Which venues already have sessions (their time zone is then locked).
  // Admins can read every session, drafts included.
  const used = new Set<string>();
  if (venues.length > 0) {
    const { data: rows, error: sErr } = await supabase
      .from("sessions")
      .select("venue_id")
      .in(
        "venue_id",
        venues.map((v) => v.id),
      );
    if (sErr) throw new Error(`Couldn't load sessions: ${sErr.message}`);
    for (const r of rows ?? []) used.add(r.venue_id as string);
  }

  return venues.map((v) => ({
    id: v.id,
    name: v.name,
    address: v.address,
    timezone: v.timezone,
    has_sessions: used.has(v.id),
    tables: [...(v.game_tables ?? [])].sort(
      (a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name),
    ),
  }));
}

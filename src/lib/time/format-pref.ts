// The signed-in user's 12-hour / 24-hour display setting (profiles.time_format).
// Signed-out visitors, and anyone whose setting can't be read, get 12-hour.
import type { SupabaseClient } from "@supabase/supabase-js";

export type TimeFormat = "12h" | "24h";
export const DEFAULT_TIME_FORMAT: TimeFormat = "12h";

export function isTimeFormat(v: unknown): v is TimeFormat {
  return v === "12h" || v === "24h";
}

export async function loadTimeFormat(
  supabase: SupabaseClient,
  userId: string | null,
): Promise<TimeFormat> {
  if (!userId) return DEFAULT_TIME_FORMAT;
  const { data, error } = await supabase
    .from("profiles")
    .select("time_format")
    .eq("id", userId)
    .maybeSingle<{ time_format: string }>();
  // A display preference must never break a page: fall back and log.
  if (error) {
    console.error(`Couldn't load time format: ${error.message}`);
    return DEFAULT_TIME_FORMAT;
  }
  return isTimeFormat(data?.time_format) ? data.time_format : DEFAULT_TIME_FORMAT;
}

// A wall-clock "HH:MM" (or "HH:MM:SS") with no date: "17:30" -> "5:30 PM" or "17:30".
export function formatClock(t: string, tf: TimeFormat = DEFAULT_TIME_FORMAT): string {
  const [h, m] = t.split(":").map(Number);
  const mm = String(m).padStart(2, "0");
  if (tf === "24h") return `${String(h).padStart(2, "0")}:${mm}`;
  const h12 = h % 12 === 0 ? 12 : h % 12;
  return `${h12}:${mm} ${h < 12 ? "AM" : "PM"}`;
}

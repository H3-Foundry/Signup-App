// Display helpers for the session board. Times are stored in UTC
// (timestamptz) and always shown in the venue's own time zone, so a player
// in another zone still sees the game's local start time, with its zone
// abbreviation (CST/CDT) so there is no doubt.
// Hours follow the viewer's setting: "5:00 PM" (12h) or "17:00" (24h).
import { DEFAULT_TIME_FORMAT, type TimeFormat } from "@/lib/time/format-pref";

function hourCycle(tf: TimeFormat): "h12" | "h23" {
  return tf === "24h" ? "h23" : "h12";
}

export function formatSessionTime(
  startsAt: string,
  endsAt: string,
  timeZone: string,
  tf: TimeFormat = DEFAULT_TIME_FORMAT,
): string {
  const fmt = new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
    hourCycle: hourCycle(tf),
    timeZone,
    timeZoneName: "short",
  });
  // formatRange collapses the shared date: "Sun, Dec 20, 5:00 – 9:00 PM CST"
  // or "Sun, Dec 20, 17:00 – 21:00 CST".
  // A session that runs past midnight keeps both dates.
  return fmt.formatRange(new Date(startsAt), new Date(endsAt));
}

// Machine-readable start for the <time> element.
export function isoStart(startsAt: string): string {
  return new Date(startsAt).toISOString();
}

export function formatLevels(min: number | null, max: number | null): string {
  if (min == null && max == null) return "Any level";
  if (min != null && max != null) return min === max ? `Level ${min}` : `Levels ${min}–${max}`;
  if (min != null) return `Level ${min}+`;
  return `Up to level ${max}`;
}

export function seatsLabel(seatsLeft: number, seatsHeld = 0): string {
  if (seatsLeft <= 0) return seatsHeld > 0 ? "Held for the waitlist" : "Full";
  return seatsLeft === 1 ? "1 seat left" : `${seatsLeft} seats left`;
}

// When signups open, in the venue's time zone: "Sun, Dec 20, 10:01 AM CST".
export function formatOpenTime(
  openAt: string,
  timeZone: string,
  tf: TimeFormat = DEFAULT_TIME_FORMAT,
): string {
  return new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
    hourCycle: hourCycle(tf),
    timeZone,
    timeZoneName: "short",
  }).format(new Date(openAt));
}

// Date only, for past sessions: "Sun, Dec 13, 2026". The year is included
// because a campaign's log can run for years.
export function formatSessionDate(startsAt: string, timeZone: string): string {
  return new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    year: "numeric",
    timeZone,
  }).format(new Date(startsAt));
}

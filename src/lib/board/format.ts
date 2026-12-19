// Display helpers for the session board. Times are stored in UTC
// (timestamptz) and always shown in the venue's own time zone, so a player
// in another zone still sees the game's local start time, with its zone
// abbreviation (CST/CDT) so there is no doubt.

export function formatSessionTime(startsAt: string, endsAt: string, timeZone: string): string {
  const fmt = new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
    timeZone,
    timeZoneName: "short",
  });
  // formatRange collapses the shared date: "Sun, Dec 20, 5:00 – 9:00 PM CST".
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

export function seatsLabel(seatsLeft: number): string {
  if (seatsLeft <= 0) return "Full";
  return seatsLeft === 1 ? "1 seat left" : `${seatsLeft} seats left`;
}

// When signups open, in the venue's time zone: "Sun, Dec 20, 10:01 AM CST".
export function formatOpenTime(openAt: string, timeZone: string): string {
  return new Intl.DateTimeFormat("en-US", {
    weekday: "short",
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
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

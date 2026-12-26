// When signups open if nobody set a time: the session's own times, else the
// campaign's, else these. Same defaults as private.session_defaults() in the
// database, which fills them in when a session is saved.
import { formatClock, type TimeFormat } from "@/lib/time/format-pref";

export const DEFAULT_OPEN = {
  priority: { days: 3, time: "10:01" },
  general: { days: 0, time: "10:01" },
};

type CampaignTimes = {
  priority_open_days_before: number | null;
  priority_open_time: string | null;
  general_open_days_before: number | null;
  general_open_time: string | null;
};

// "0 days before at 10:01" -> "the session's day at 10:01".
export function describeOpen(days: number, time: string, tf: TimeFormat): string {
  const at = formatClock(time, tf);
  return days === 0 ? `the session's day at ${at}` : `${days} day${days === 1 ? "" : "s"} before, at ${at}`;
}

// The hint above a session's two opening times: what empty means.
export function emptyTimesHint(c: CampaignTimes, tf: TimeFormat): string {
  const p = DEFAULT_OPEN.priority;
  const g = DEFAULT_OPEN.general;
  const everyone = describeOpen(c.general_open_days_before ?? g.days, c.general_open_time ?? g.time, tf);
  const regulars = describeOpen(c.priority_open_days_before ?? p.days, c.priority_open_time ?? p.time, tf);
  return `Leave empty for the usual times: everyone from ${everyone}; regulars from ${regulars}. These follow the session if you change its date; times you set yourself stay. Times are the venue's local time.`;
}

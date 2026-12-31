// Reads for the session pages of the DM/admin area. Every query runs as the
// signed-in user, so row-level security decides which sessions (drafts
// included) and signups they can see: admins see all, campaign DMs their
// campaigns', a fill-in DM the sessions they're named on.
import { createHash } from "node:crypto";
import type { SupabaseClient } from "@supabase/supabase-js";
import { SESSION_FORM } from "@/lib/messages";
import type { RegularRule } from "./regulars";

export type SessionStatus = "draft" | "published" | "cancelled";

export type ManagedSession = {
  id: string;
  campaign_id: string;
  title: string;
  venue_id: string;
  table_id: string;
  dm_id: string | null;
  starts_at: string;
  ends_at: string;
  seat_cap: number;
  min_level: number | null;
  max_level: number | null;
  description: string | null;
  status: SessionStatus;
  priority_open_at: string | null;
  general_open_at: string | null;
  recap: string | null;
  venue_timezone: string;
  table_label: string;
  confirmed: number;
};

export type TableOption = { id: string; venue_id: string; label: string; timezone: string };
export type DmOption = { id: string; display_name: string };

const SESSION_COLUMNS =
  "id, campaign_id, title, venue_id, table_id, dm_id, starts_at, ends_at, seat_cap, " +
  "min_level, max_level, description, status, priority_open_at, general_open_at, recap, " +
  "venues(timezone), game_tables(name, venues(name))";

type SessionRow = Omit<ManagedSession, "venue_timezone" | "table_label" | "confirmed"> & {
  venues: { timezone: string } | null;
  game_tables: { name: string; venues: { name: string } | null } | null;
};

function toManaged(r: SessionRow, confirmed: Map<string, number>): ManagedSession {
  const { venues, game_tables, ...rest } = r;
  return {
    ...rest,
    venue_timezone: venues?.timezone ?? "America/Chicago",
    table_label: `${game_tables?.venues?.name ?? "?"} · ${game_tables?.name ?? "?"}`,
    confirmed: confirmed.get(r.id) ?? 0,
  };
}

// Confirmed seat counts, read from signups (managers can read their sessions').
async function confirmedCounts(supabase: SupabaseClient, ids: string[]) {
  const counts = new Map<string, number>();
  if (ids.length === 0) return counts;
  const { data, error } = await supabase
    .from("signups")
    .select("session_id")
    .in("session_id", ids)
    .eq("status", "confirmed");
  if (error) throw new Error(`Couldn't load signups: ${error.message}`);
  for (const row of data ?? []) {
    const id = row.session_id as string;
    counts.set(id, (counts.get(id) ?? 0) + 1);
  }
  return counts;
}

// Every session of one campaign, newest first.
export async function loadCampaignSessions(supabase: SupabaseClient, campaignId: string) {
  const { data, error } = await supabase
    .from("sessions")
    .select(SESSION_COLUMNS)
    .eq("campaign_id", campaignId)
    .order("starts_at", { ascending: false })
    .overrideTypes<SessionRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load sessions: ${error.message}`);
  const rows = data ?? [];
  const counts = await confirmedCounts(supabase, rows.map((r) => r.id));
  return rows.map((r) => toManaged(r, counts));
}

// Sessions where this user is the named DM: those that aren't over yet, soonest
// first, or the published ones that are, latest first.
export async function loadDmSessions(supabase: SupabaseClient, userId: string, now: Date, past = false) {
  const named = supabase.from("sessions").select(SESSION_COLUMNS).eq("dm_id", userId);
  const { data, error } = await (
    past ? named.lte("ends_at", now.toISOString()).eq("status", "published") : named.gt("ends_at", now.toISOString())
  )
    .order("starts_at", { ascending: !past })
    .overrideTypes<SessionRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load your sessions: ${error.message}`);
  const rows = data ?? [];
  const counts = await confirmedCounts(supabase, rows.map((r) => r.id));
  return rows.map((r) => toManaged(r, counts));
}

// What the signed-in user may do with this session. Someone who left the
// campaign can still read the sessions they ran. On a database without the
// migration (20261230000000), being named is enough to edit.
export async function sessionAccess(
  supabase: SupabaseClient,
  session: ManagedSession,
  userId: string,
): Promise<"edit" | "read" | null> {
  const { data, error } = await supabase.rpc("session_access", { p_session_id: session.id });
  if (error?.code === "PGRST202") return session.dm_id === userId ? "edit" : null;
  if (error) throw new Error(`Couldn't check who runs the session: ${error.message}`);
  return data === "edit" || data === "read" ? data : null;
}

export async function loadSession(supabase: SupabaseClient, id: string) {
  const { data, error } = await supabase
    .from("sessions")
    .select(SESSION_COLUMNS)
    .eq("id", id)
    .maybeSingle<SessionRow>();
  if (error) {
    if (error.code === "22P02") return null; // malformed id
    throw new Error(`Couldn't load the session: ${error.message}`);
  }
  if (!data) return null;
  const counts = await confirmedCounts(supabase, [data.id]);
  return toManaged(data, counts);
}

// ---- has it changed since the page was opened? -------------------------------
// The edit form writes every field, so saving an old page would undo what
// someone else changed since. The form carries a fingerprint of the details it
// was opened with, and the save is refused if they're different by then. Only
// the form's own fields count: a recap, attendance or a signup doesn't.
export type SessionDetails = Pick<
  ManagedSession,
  | "title"
  | "table_id"
  | "dm_id"
  | "starts_at"
  | "ends_at"
  | "seat_cap"
  | "min_level"
  | "max_level"
  | "description"
  | "status"
  | "priority_open_at"
  | "general_open_at"
> &
  Partial<RegularRule>; // missing on a database without the regulars rule

export function sessionVersion(s: SessionDetails): string {
  const details = [
    s.title,
    s.table_id,
    s.dm_id,
    Date.parse(s.starts_at),
    Date.parse(s.ends_at),
    s.seat_cap,
    s.min_level,
    s.max_level,
    s.description,
    s.status,
    s.priority_open_at && Date.parse(s.priority_open_at),
    s.general_open_at && Date.parse(s.general_open_at),
    s.regular_n ?? null,
    s.regular_m ?? null,
  ];
  return createHash("sha256").update(JSON.stringify(details)).digest("hex");
}

// The same for the recap, which has its own form.
export function recapVersion(recap: string | null): string {
  return createHash("sha256").update(recap ?? "").digest("hex");
}

// The opening times a DM set on a session; null for the usual ones, which the
// database fills in, and on a database without early signup.
export async function loadOwnOpenTimes(supabase: SupabaseClient, sessionId: string) {
  const { data } = await supabase
    .from("sessions")
    .select("general_open_at, priority_open_at, general_open_custom, priority_open_custom")
    .eq("id", sessionId)
    .maybeSingle<{
      general_open_at: string | null;
      priority_open_at: string | null;
      general_open_custom: boolean;
      priority_open_custom: boolean;
    }>();
  return {
    general: data?.general_open_custom ? data.general_open_at : null,
    priority: data?.priority_open_custom ? data.priority_open_at : null,
  };
}

type TableRow = {
  id: string;
  name: string;
  venue_id: string;
  sort_order: number;
  venues: { name: string; timezone: string } | null;
};

export async function loadTableOptions(supabase: SupabaseClient): Promise<TableOption[]> {
  const { data, error } = await supabase
    .from("game_tables")
    .select("id, name, venue_id, sort_order, venues(name, timezone)")
    .overrideTypes<TableRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load tables: ${error.message}`);
  return (data ?? [])
    .map((t) => ({
      id: t.id,
      venue_id: t.venue_id,
      label: `${t.venues?.name ?? "?"} · ${t.name}`,
      timezone: t.venues?.timezone ?? "America/Chicago",
      venue: t.venues?.name ?? "",
      sort: t.sort_order,
    }))
    .sort((a, b) => a.venue.localeCompare(b.venue) || a.sort - b.sort || a.label.localeCompare(b.label))
    .map(({ id, venue_id, label, timezone }) => ({ id, venue_id, label, timezone }));
}

export async function loadDmOptions(supabase: SupabaseClient): Promise<DmOption[]> {
  const { data, error } = await supabase.rpc("list_dms");
  if (error) throw new Error(`Couldn't load the DM list: ${error.message}`);
  return (data ?? []) as DmOption[];
}

// Does this database message players when a session is moved or cancelled
// (20261230030000)? Its overlap check came with it; asking about the
// session's own time finds nothing.
export async function playersAreTold(supabase: SupabaseClient, session: ManagedSession): Promise<boolean> {
  const { error } = await supabase.rpc("preview_session_clashes", {
    p_session_id: session.id,
    p_starts_at: session.starts_at,
    p_ends_at: session.ends_at,
  });
  return !error;
}

// The list to pick from, plus the DM a session already has if they've lost the
// role: without them, the next save would take their name off.
export async function withCurrentDm(supabase: SupabaseClient, dms: DmOption[], session: ManagedSession) {
  if (!session.dm_id || dms.some((d) => d.id === session.dm_id)) return dms;
  const { data } = await supabase
    .from("session_board")
    .select("dm_name")
    .eq("id", session.id)
    .maybeSingle<{ dm_name: string | null }>();
  return [...dms, { id: session.dm_id, display_name: SESSION_FORM.formerDm(data?.dm_name ?? null) }];
}

// ---- times -----------------------------------------------------------------
// The form works in the venue's local date and time. Converting to UTC is left
// to Postgres: the action sends "2026-12-20 17:00 America/Chicago", which
// timestamptz parses with the right offset for that date (CST or CDT).

// UTC timestamp -> { date: "2026-12-20", time: "17:00" } at the venue.
export function toLocalParts(iso: string, timeZone: string): { date: string; time: string } {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(new Date(iso));
  const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "";
  return { date: `${get("year")}-${get("month")}-${get("day")}`, time: `${get("hour")}:${get("minute")}` };
}

// For <input type="datetime-local">: "2026-12-20T10:01", or "" for none.
export function toLocalInput(iso: string | null, timeZone: string): string {
  if (!iso) return "";
  const { date, time } = toLocalParts(iso, timeZone);
  return `${date}T${time}`;
}

// What a new session starts with: copied from the campaign's latest
// non-cancelled session (owner decision: levels carry over), else from the
// campaign's own defaults.
export type SessionDefaults = {
  table_id: string;
  seat_cap: number | null;
  min_level: number | null;
  max_level: number | null;
  start_time: string;
  end_time: string;
  dm_id: string | null;
};

// The last session that actually happened (owner decision 2026-12-19): published
// and started before now. Upcoming, cancelled and draft sessions don't count.
export function lastPlayed(sessions: ManagedSession[], now: Date): ManagedSession | undefined {
  return sessions.find((s) => s.status === "published" && new Date(s.starts_at) <= now);
}

export function newSessionDefaults(
  sessions: ManagedSession[], // newest first
  campaign: { usual_table_id: string | null; start_min_level: number | null; start_max_level: number | null },
  userId: string,
  now: Date,
): SessionDefaults {
  const prev = lastPlayed(sessions, now);
  if (prev) {
    return {
      table_id: prev.table_id,
      seat_cap: prev.seat_cap,
      min_level: prev.min_level,
      max_level: prev.max_level,
      start_time: toLocalParts(prev.starts_at, prev.venue_timezone).time,
      end_time: toLocalParts(prev.ends_at, prev.venue_timezone).time,
      dm_id: prev.dm_id,
    };
  }
  return {
    table_id: campaign.usual_table_id ?? "",
    seat_cap: null,
    min_level: campaign.start_min_level,
    max_level: campaign.start_max_level,
    start_time: "",
    end_time: "",
    dm_id: userId,
  };
}

"use server";

// Session create and edit for DMs and admins. The checks here give clear
// messages; the database is the real guard: row-level security only lets a
// campaign's DMs (or an admin) create its sessions, and only its DMs, the
// session's own DM or an admin edit one. Triggers refuse a seat cap below the
// confirmed count (CAP_BELOW_CONFIRMED; lower_seat_cap() is the way to do that) and a non-DM as the session's DM
// (DM_NOT_ELIGIBLE); a constraint refuses two sessions on one table at once.
import { refresh } from "next/cache";
import { redirect } from "next/navigation";
import { levelField, textField } from "@/lib/form-data";
import {
  ATTENDANCE,
  CLASH,
  DB_ATTENDANCE,
  DB_LOWER_CAP,
  DB_SESSION,
  LOWER_CAP,
  RECAP,
  SESSION_FORM,
  dbMessage,
} from "@/lib/messages";
import { RECAP_MAX } from "@/lib/manage/recap";
import { parseRegulars, type RegularRule } from "@/lib/manage/regulars";
import { recapVersion, sessionVersion, toLocalInput, toLocalParts, type SessionDetails } from "@/lib/manage/sessions";
import { signedInClient, type createClient } from "@/lib/supabase/server";

// Players who'd lose their seat under a lower cap, in their new waitlist order.
export type SeatMoves = {
  cap: number;
  restSaved?: boolean; // the rest of the form is already saved
  players: { signupId: string; name: string; character: string }[];
};
// Another session some of this one's players also have a seat in at the new time.
export type Clash = {
  sessionId: string;
  title: string;
  campaign: string;
  startsAt: string;
  timezone: string;
  players: string[];
};
export type Clashes = { sessions: Clash[]; key: string };
// moves, clashes: the DM has to confirm these before anything is saved. The
// confirm button sends confirmKey back, so the OK is for exactly this list.
// version: the details as last saved from this form (see sessionVersion()).
// stale: refused because the session changed since the page was opened.
export type FormState = {
  ok: boolean;
  message: string;
  moves?: SeatMoves;
  clashes?: Clashes;
  confirmKey?: string;
  version?: string;
  stale?: boolean;
} | null;

const TITLE_MAX = 120;
const DESCRIPTION_MAX = 4000;
const STATUSES = ["draft", "published", "cancelled"] as const;

// "2026-12-20" + 1 day, with no time zone involved.
function nextDay(date: string): string {
  const [y, m, d] = date.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d + 1)).toISOString().slice(0, 10);
}

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

type Parsed = {
  fields: {
    title: string | null;
    table_id: string;
    dm_id: string | null;
    seat_cap: number;
    min_level: number | null;
    max_level: number | null;
    description: string | null;
    status: (typeof STATUSES)[number];
  } & Partial<RegularRule>;
  // Local wall-clock values at the venue, "YYYY-MM-DD HH:MM".
  start: string;
  end: string;
  generalOpen: string | null;
  priorityOpen: string | null;
};

function parseSession(formData: FormData): Parsed | string {
  const title = textField(formData, "title");
  if (title.length > TITLE_MAX) return SESSION_FORM.titleLength(TITLE_MAX);

  const date = textField(formData, "date");
  if (!DATE_RE.test(date)) return SESSION_FORM.pickDate;
  const startTime = textField(formData, "start_time");
  const endTime = textField(formData, "end_time");
  if (!TIME_RE.test(startTime) || !TIME_RE.test(endTime)) return SESSION_FORM.pickTimes;
  // Quarter hours only (owner decision), unless the session already had that
  // exact time from before the rule.
  const quarter = (t: string) => ["00", "15", "30", "45"].includes(t.slice(3));
  const keep = (key: string, t: string) => textField(formData, key) === t;
  if (
    (!quarter(startTime) && !keep("orig_start_time", startTime)) ||
    (!quarter(endTime) && !keep("orig_end_time", endTime))
  ) {
    return SESSION_FORM.quarterHours;
  }
  // An end time at or before the start means the session runs past midnight.
  const endDate = endTime <= startTime ? nextDay(date) : date;

  const tableId = textField(formData, "table_id");
  if (!tableId) return SESSION_FORM.pickTable;

  const capRaw = textField(formData, "seat_cap");
  if (!/^\d{1,2}$/.test(capRaw) || Number(capRaw) < 1 || Number(capRaw) > 50) {
    return SESSION_FORM.badCap;
  }

  const minLevel = levelField(formData, "min_level");
  const maxLevel = levelField(formData, "max_level");
  if (minLevel === undefined || maxLevel === undefined) return SESSION_FORM.levelRange;
  if (minLevel !== null && maxLevel !== null && minLevel > maxLevel) return SESSION_FORM.levelOrder;

  const rawDescription = formData.get("description");
  const description =
    typeof rawDescription === "string" ? rawDescription.replace(/\r\n/g, "\n").trim() : "";
  if (description.length > DESCRIPTION_MAX) return SESSION_FORM.descriptionTooLong(DESCRIPTION_MAX);

  const status = textField(formData, "status");
  if (!(STATUSES as readonly string[]).includes(status)) return SESSION_FORM.badStatus;

  const regulars = parseRegulars(formData);
  if (typeof regulars === "string") return regulars;

  const start = `${date} ${startTime}`;
  // datetime-local gives "2026-12-20T10:01".
  const open = (key: string): string | null | undefined => {
    const raw = textField(formData, key);
    if (raw === "") return null;
    const m = /^(\d{4}-\d{2}-\d{2})T(([01]\d|2[0-3]):[0-5]\d)(:\d{2})?$/.exec(raw);
    return m ? `${m[1]} ${m[2]}` : undefined;
  };
  const generalOpen = open("general_open_at");
  const priorityOpen = open("priority_open_at");
  if (generalOpen === undefined || priorityOpen === undefined) return SESSION_FORM.badOpenTime;
  // Same zone and format on both sides, so plain string order is time order.
  if ((generalOpen && generalOpen >= start) || (priorityOpen && priorityOpen >= start)) {
    return SESSION_FORM.openAfterStart;
  }
  if (generalOpen && priorityOpen && priorityOpen > generalOpen) {
    return SESSION_FORM.priorityAfterGeneral;
  }

  return {
    fields: {
      title: title || null,
      table_id: tableId,
      dm_id: textField(formData, "dm_id") || null,
      seat_cap: Number(capRaw),
      min_level: minLevel,
      max_level: maxLevel,
      description: description || null,
      status: status as Parsed["fields"]["status"],
      ...regulars,
    },
    start,
    end: `${endDate} ${endTime}`,
    generalOpen,
    priorityOpen,
  };
}

function dbError(error: { code?: string; message: string }, fallback: string): string {
  switch (error.code) {
    case "23P01": // sessions_no_table_overlap
      return SESSION_FORM.tableBooked;
    case "23503":
    case "22P02":
      return SESSION_FORM.badOption;
    case "42501": // RLS: e.g. a fill-in DM naming someone else as the session's DM
      return SESSION_FORM.notYours;
    default:
      return dbMessage(DB_SESSION, error.message, fallback);
  }
}

// The table decides the venue, and the venue's time zone turns the local
// times into real timestamps (Postgres does the conversion).
async function tableVenue(supabase: Awaited<ReturnType<typeof createClient>>, tableId: string) {
  const { data } = await supabase
    .from("game_tables")
    .select("venue_id, venues(timezone)")
    .eq("id", tableId)
    .maybeSingle<{ venue_id: string; venues: { timezone: string } | null }>();
  if (!data?.venues) return null;
  return { venueId: data.venue_id, tz: data.venues.timezone };
}

export async function createSession(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: SESSION_FORM.signedOut };

  const campaignId = textField(formData, "campaign_id");
  const parsed = parseSession(formData);
  if (typeof parsed === "string") return { ok: false, message: parsed };
  const venue = await tableVenue(supabase, parsed.fields.table_id);
  if (!venue) return { ok: false, message: SESSION_FORM.badOption };

  const row: Record<string, unknown> = {
    ...parsed.fields,
    campaign_id: campaignId,
    venue_id: venue.venueId,
    starts_at: `${parsed.start} ${venue.tz}`,
    ends_at: `${parsed.end} ${venue.tz}`,
  };
  // Left out when empty, so the database fills them from the campaign's
  // defaults (and the title from the campaign name).
  if (row.title === null) delete row.title;
  if (parsed.generalOpen) row.general_open_at = `${parsed.generalOpen} ${venue.tz}`;
  if (parsed.priorityOpen) row.priority_open_at = `${parsed.priorityOpen} ${venue.tz}`;

  const { data, error } = await supabase
    .from("sessions")
    .insert(row)
    .select("id")
    .single<{ id: string }>();
  if (error) {
    const message =
      error.code === "42501" ? SESSION_FORM.notYourCampaign : dbError(error, SESSION_FORM.createFailed);
    return { ok: false, message };
  }

  redirect(`/manage/sessions/${data.id}?created=1`);
}

// Which of the form's two opening times still show the usual time the database
// filled in (not one a DM set). None on a database without early signup.
async function untouchedUsualTimes(
  supabase: Awaited<ReturnType<typeof createClient>>,
  sessionId: string,
  formData: FormData,
): Promise<("general_open_at" | "priority_open_at")[]> {
  const { data } = await supabase
    .from("sessions")
    .select("general_open_at, priority_open_at, general_open_custom, priority_open_custom, venues(timezone)")
    .eq("id", sessionId)
    .maybeSingle<{
      general_open_at: string | null;
      priority_open_at: string | null;
      general_open_custom: boolean;
      priority_open_custom: boolean;
      venues: { timezone: string } | null;
    }>();
  if (!data?.venues) return [];
  const tz = data.venues.timezone;
  const untouched = (key: "general_open_at" | "priority_open_at", custom: boolean) =>
    !custom && data[key] !== null && textField(formData, key) === toLocalInput(data[key], tz);
  return [
    ...(untouched("general_open_at", data.general_open_custom) ? (["general_open_at"] as const) : []),
    ...(untouched("priority_open_at", data.priority_open_custom) ? (["priority_open_at"] as const) : []),
  ];
}

// Who would lose their seat at this cap. Empty when everyone fits, and on a
// database without lower_seat_cap(): there, saving is refused as before.
async function seatMoves(
  supabase: Awaited<ReturnType<typeof createClient>>,
  sessionId: string,
  cap: number,
): Promise<SeatMoves["players"] | string> {
  const { count, error: countError } = await supabase
    .from("signups")
    .select("id", { count: "exact", head: true })
    .eq("session_id", sessionId)
    .eq("status", "confirmed");
  if (countError) return `${LOWER_CAP.previewFailed}: ${countError.message}`;
  if ((count ?? 0) <= cap) return [];
  const { data, error } = await supabase.rpc("preview_lower_seat_cap", {
    p_session_id: sessionId,
    p_cap: cap,
  });
  if (error?.code === "PGRST202") return [];
  if (error) return dbMessage(DB_LOWER_CAP, error.message, LOWER_CAP.previewFailed);
  const rows = (data ?? []) as { signup_id: string; player_name: string; character_name: string }[];
  return rows.map((r) => ({ signupId: r.signup_id, name: r.player_name, character: r.character_name }));
}

// Other sessions this session's players would newly overlap with at this time.
// None on a database without the check (20261230030000).
async function findClashes(
  supabase: Awaited<ReturnType<typeof createClient>>,
  sessionId: string,
  start: string,
  end: string,
): Promise<Clashes | string> {
  const { data, error } = await supabase.rpc("preview_session_clashes", {
    p_session_id: sessionId,
    p_starts_at: start,
    p_ends_at: end,
  });
  if (error?.code === "PGRST202") return { sessions: [], key: "" };
  if (error) return `${CLASH.previewFailed}: ${error.message}`;
  const rows = (data ?? []) as {
    signup_id: string;
    player_name: string;
    other_session_id: string;
    other_title: string;
    other_campaign: string;
    other_starts_at: string;
    other_timezone: string;
  }[];
  const sessions = new Map<string, Clash>();
  for (const r of rows) {
    const found = sessions.get(r.other_session_id);
    if (found) found.players.push(r.player_name);
    else {
      sessions.set(r.other_session_id, {
        sessionId: r.other_session_id,
        title: r.other_title,
        campaign: r.other_campaign,
        startsAt: r.other_starts_at,
        timezone: r.other_timezone,
        players: [r.player_name],
      });
    }
  }
  const key = rows.map((r) => `${r.other_session_id}:${r.signup_id}`).sort().join(",");
  return { sessions: [...sessions.values()], key };
}

export async function updateSession(prev: FormState, formData: FormData): Promise<FormState> {
  const result = await saveSession(formData);
  // An attempt that saved nothing keeps the version of the last save.
  return result && { ...result, version: result.version ?? prev?.version };
}

async function saveSession(formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: SESSION_FORM.signedOut };

  const sessionId = textField(formData, "session_id");
  if (!sessionId) return { ok: false, message: SESSION_FORM.notYours };

  // Changed since the page was opened: save nothing.
  const { data: current, error: readError } = await supabase
    .from("sessions")
    .select("*")
    .eq("id", sessionId)
    .maybeSingle<SessionDetails & { updated_at: string }>();
  if (readError) return { ok: false, message: `${SESSION_FORM.saveFailed}: ${readError.message}` };
  if (!current) return { ok: false, message: SESSION_FORM.notYours };
  if (textField(formData, "version") !== sessionVersion(current)) {
    // Someone who opened it as cancelled isn't told it was cancelled just now.
    const cancelled = current.status === "cancelled" && textField(formData, "orig_status") !== "cancelled";
    return {
      ok: false,
      message: cancelled ? SESSION_FORM.cancelledMeanwhile : SESSION_FORM.changed,
      stale: true,
    };
  }

  // A usual opening time the DM didn't touch isn't theirs to validate or save:
  // the database moves it along if the date changes.
  const usual = await untouchedUsualTimes(supabase, sessionId, formData);
  for (const key of usual) formData.delete(key);
  const parsed = parseSession(formData);
  if (typeof parsed === "string") return { ok: false, message: parsed };
  const venue = await tableVenue(supabase, parsed.fields.table_id);
  if (!venue) return { ok: false, message: SESSION_FORM.badOption };

  // Not to be confirmed first and then refused: the database checks both too.
  const localNow = toLocalParts(new Date().toISOString(), venue.tz);
  const toFuture = parsed.start > `${localNow.date} ${localNow.time}`;
  if (current.status !== "draft" && new Date(current.ends_at) <= new Date() && toFuture) {
    return { ok: false, message: DB_SESSION.SESSION_ENDED };
  }

  // A cap below the signups: show the DM who would move, and save nothing
  // until they confirm that same list. Only a published session has a waitlist;
  // for any other the database refuses the cap.
  const cap = parsed.fields.seat_cap;
  const players =
    parsed.fields.status === "published" ? await seatMoves(supabase, sessionId, cap) : [];
  if (typeof players === "string") return { ok: false, message: players };
  const moving = players.map((p) => p.signupId);
  // A new time that puts players in two games at once: the same.
  const clashes =
    parsed.fields.status === "published"
      ? await findClashes(supabase, sessionId, `${parsed.start} ${venue.tz}`, `${parsed.end} ${venue.tz}`)
      : { sessions: [], key: "" };
  if (typeof clashes === "string") return { ok: false, message: clashes };
  const confirmKey = `${moving.join(",")}|${clashes.key}`;
  const confirmed = textField(formData, "confirm");
  if (confirmKey !== "|" && confirmed !== confirmKey) {
    const movesChanged = confirmed.split("|")[0] !== moving.join(",");
    return {
      ok: false,
      message: !confirmed ? "" : movesChanged ? LOWER_CAP.changed : CLASH.changed,
      moves: moving.length > 0 ? { cap, players } : undefined,
      clashes: clashes.sessions.length > 0 ? clashes : undefined,
      confirmKey,
    };
  }

  const fields: Record<string, unknown> = { ...parsed.fields };
  // Lowered last, together with the moves.
  if (moving.length > 0) delete fields.seat_cap;
  if (fields.title === null) {
    // The title can't be empty: fall back to the campaign name, as on create.
    const { data } = await supabase
      .from("sessions")
      .select("campaigns(name)")
      .eq("id", sessionId)
      .maybeSingle<{ campaigns: { name: string } | null }>();
    fields.title = data?.campaigns?.name ?? "Session";
  }

  // RLS: zero rows updated means this user doesn't manage the session.
  // Empty open times: the database fills in the campaign's or the default
  // ones (private.session_defaults), as on create.
  const { data, error } = await supabase
    .from("sessions")
    .update({
      ...fields,
      venue_id: venue.venueId,
      starts_at: `${parsed.start} ${venue.tz}`,
      ends_at: `${parsed.end} ${venue.tz}`,
      ...(!usual.includes("general_open_at") && {
        general_open_at: parsed.generalOpen ? `${parsed.generalOpen} ${venue.tz}` : null,
      }),
      ...(!usual.includes("priority_open_at") && {
        priority_open_at: parsed.priorityOpen ? `${parsed.priorityOpen} ${venue.tz}` : null,
      }),
    })
    .eq("id", sessionId)
    // Nobody saved it between the check above and now.
    .eq("updated_at", current.updated_at)
    .select("*")
    .overrideTypes<(SessionDetails & { updated_at: string })[], { merge: false }>();
  if (error) return { ok: false, message: dbError(error, SESSION_FORM.saveFailed) };
  if (!data?.length) {
    const { data: after } = await supabase
      .from("sessions")
      .select("updated_at")
      .eq("id", sessionId)
      .maybeSingle<{ updated_at: string }>();
    return after && after.updated_at !== current.updated_at
      ? { ok: false, message: SESSION_FORM.changed, stale: true }
      : { ok: false, message: SESSION_FORM.notYours };
  }
  const saved = data[0];
  const version = sessionVersion(saved);

  if (moving.length > 0) {
    const { error: capError } = await supabase.rpc("lower_seat_cap", {
      p_session_id: sessionId,
      p_cap: cap,
      p_signup_ids: moving,
    });
    if (capError?.message.includes("MOVES_CHANGED")) {
      const now = await seatMoves(supabase, sessionId, cap);
      refresh();
      if (typeof now === "string") return { ok: false, message: now, version };
      if (now.length === 0) return { ok: false, message: LOWER_CAP.changedFits, version };
      return {
        ok: false,
        message: LOWER_CAP.changed,
        moves: { cap, players: now, restSaved: true },
        confirmKey: `${now.map((p) => p.signupId).join(",")}|`,
        version,
      };
    }
    refresh();
    if (capError) {
      const why = dbMessage(DB_LOWER_CAP, capError.message, SESSION_FORM.saveFailed);
      return { ok: false, message: `${LOWER_CAP.failed}. ${why}`, version };
    }
    return {
      ok: true,
      message: LOWER_CAP.done(moving.length),
      version: sessionVersion({ ...saved, seat_cap: cap }),
    };
  }

  refresh();
  return { ok: true, message: SESSION_FORM.saved, version };
}

// Write, change or clear (empty) a session's recap. Same managers as the
// session itself (RLS). Only for sessions that have started and weren't
// cancelled: the public pages only show recaps of past, not-cancelled sessions.
// Refused if the recap changed since the page was opened.
export async function updateRecap(prev: FormState, formData: FormData): Promise<FormState> {
  const result = await saveRecap(formData);
  // An attempt that saved nothing keeps the version of the last save.
  return result && { ...result, version: result.version ?? prev?.version };
}

async function saveRecap(formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: SESSION_FORM.signedOut };

  const sessionId = textField(formData, "session_id");
  if (!sessionId) return { ok: false, message: SESSION_FORM.notYours };
  // Keep the DM's line breaks; only trim the ends.
  const recap = textField(formData, "recap");
  if (recap.length > RECAP_MAX) return { ok: false, message: RECAP.tooLong(RECAP_MAX) };

  const { data: current, error: readError } = await supabase
    .from("sessions")
    .select("starts_at, status, recap, updated_at")
    .eq("id", sessionId)
    .maybeSingle<{ starts_at: string; status: string; recap: string | null; updated_at: string }>();
  if (readError) return { ok: false, message: `${RECAP.saveFailed}: ${readError.message}` };
  if (!current) return { ok: false, message: SESSION_FORM.notYours };
  if (current.status === "cancelled") return { ok: false, message: RECAP.cancelled };
  if (new Date(current.starts_at) > new Date()) return { ok: false, message: RECAP.notStarted };
  if (textField(formData, "version") !== recapVersion(current.recap)) {
    return { ok: false, message: RECAP.changed, stale: true };
  }

  // RLS: zero rows updated means this user doesn't manage the session.
  const { data, error } = await supabase
    .from("sessions")
    .update({ recap: recap === "" ? null : recap })
    .eq("id", sessionId)
    // Nobody saved it between the check above and now.
    .eq("updated_at", current.updated_at)
    .select("recap")
    .overrideTypes<{ recap: string | null }[], { merge: false }>();
  if (error) return { ok: false, message: `${RECAP.saveFailed}: ${error.message}` };
  if (!data?.length) {
    const { data: after } = await supabase
      .from("sessions")
      .select("updated_at")
      .eq("id", sessionId)
      .maybeSingle<{ updated_at: string }>();
    return after && after.updated_at !== current.updated_at
      ? { ok: false, message: RECAP.changed, stale: true }
      : { ok: false, message: SESSION_FORM.notYours };
  }

  refresh();
  return { ok: true, message: recap === "" ? RECAP.cleared : RECAP.saved, version: recapVersion(data[0].recap) };
}

// Who came. save_attendance() checks everything (who may save, that the
// session has started, that everyone with a seat is marked) and replaces the
// session's whole sheet. The form sends one mark_<player id> per person.
export async function saveAttendance(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: SESSION_FORM.signedOut };

  const marked = (value: string) =>
    [...formData.entries()]
      .filter(([k, v]) => k.startsWith("mark_") && v === value)
      .map(([k]) => k.slice("mark_".length));
  const came = marked("came");
  // The field is missing on a database that can't store the number.
  const guestsText = formData.has("guests") ? textField(formData, "guests") || "0" : null;
  if (guestsText !== null && !/^\d{1,2}$/.test(guestsText)) {
    return { ok: false, message: DB_ATTENDANCE.ATTENDANCE_BAD_GUESTS };
  }
  const guests = Number(guestsText ?? 0);
  const { error } = await supabase.rpc("save_attendance", {
    p_session_id: textField(formData, "session_id"),
    p_came: came,
    p_absent: marked("absent"),
    ...(guestsText !== null && { p_guests: guests }),
  });
  if (error) return { ok: false, message: dbMessage(DB_ATTENDANCE, error.message, ATTENDANCE.saveFailed) };

  refresh();
  const message =
    came.length > 0 ? ATTENDANCE.saved : guests > 0 ? ATTENDANCE.savedGuestsOnly : ATTENDANCE.savedNobody;
  return { ok: true, message };
}

// "This game didn't happen": cancels a game that is over and has no attendance.
// Nobody gets a message, because the game's time has passed.
export async function markDidntHappen(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: SESSION_FORM.signedOut };

  const sessionId = textField(formData, "session_id");
  const { data: sheet, error: sheetError } = await supabase
    .from("attendance_sheets")
    .select("id")
    .eq("session_id", sessionId)
    .maybeSingle();
  if (sheetError) return { ok: false, message: `${ATTENDANCE.didntHappenFailed}: ${sheetError.message}` };
  if (sheet) return { ok: false, message: ATTENDANCE.didntHappenChanged };

  // RLS: zero rows updated means this user doesn't manage the session, or it
  // was changed meanwhile.
  const { data, error } = await supabase
    .from("sessions")
    .update({ status: "cancelled" })
    .eq("id", sessionId)
    .eq("status", "published")
    .lte("ends_at", new Date().toISOString())
    .select("id");
  if (error) return { ok: false, message: dbError(error, ATTENDANCE.didntHappenFailed) };
  if (!data?.length) return { ok: false, message: ATTENDANCE.didntHappenChanged };

  redirect("/manage/attendance?cancelled=1");
}

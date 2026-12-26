"use server";

// Campaign create and edit for DMs and admins. Each action checks the login
// itself (server actions can be called by a direct POST, not only from our
// forms), but the real guard is the database: the queries run as the signed-in
// user, and row-level security only lets DMs create campaigns and only lets a
// campaign's own DMs (or an admin) change it, and only the columns used here.
import { refresh } from "next/cache";
import { redirect } from "next/navigation";
import { DEFAULT_OPEN } from "@/lib/manage/open-times";
import { parseRegulars, type RegularRule } from "@/lib/manage/regulars";
import { MANAGE } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

export type FormState = { ok: boolean; message: string } | null;

const NAME_MAX = 80;
const DAYS_MAX = 30;
const DESCRIPTION_MAX = 4000; // matches the check on campaigns.description

async function signedInClient() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;
  return { supabase, userId: typeof userId === "string" ? userId : null };
}

function text(formData: FormData, key: string): string {
  const v = formData.get(key);
  return typeof v === "string" ? v.trim() : "";
}

type OpenDefault = { days: number | null; time: string | null; minutes: number | null };

// Minutes relative to midnight of the session's day; earlier = smaller.
function openMinutes(days: number, time: string): number {
  const [hh, mm] = time.split(":").map(Number);
  return -days * 1440 + hh * 60 + mm;
}

// One "signups open N days before, at HH:MM" pair. Both empty = the default.
function parseOpen(formData: FormData, prefix: string, label: string): OpenDefault | string {
  const daysRaw = text(formData, `${prefix}_days`);
  const timeRaw = text(formData, `${prefix}_time`);
  if (daysRaw === "" && timeRaw === "") return { days: null, time: null, minutes: null };
  if (daysRaw === "" || timeRaw === "") return MANAGE.openPair(label);
  if (!/^\d{1,2}$/.test(daysRaw) || Number(daysRaw) > DAYS_MAX) return MANAGE.openDays(DAYS_MAX);
  const m = /^([01]\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?$/.exec(timeRaw);
  if (!m) return MANAGE.badTime;
  const days = Number(daysRaw);
  const time = `${m[1]}:${m[2]}`;
  return { days, time, minutes: openMinutes(days, time) };
}

type CampaignFields = {
  name: string;
  type_id: string;
  status_id: string;
  usual_table_id: string | null;
  priority_open_days_before: number | null;
  priority_open_time: string | null;
  general_open_days_before: number | null;
  general_open_time: string | null;
  start_min_level: number | null;
  start_max_level: number | null;
  description: string | null;
} & Partial<RegularRule>;

// Optional level 1-20; empty = none. Returns undefined when invalid.
function parseLevel(formData: FormData, key: string): number | null | undefined {
  const raw = text(formData, key);
  if (raw === "") return null;
  if (!/^\d{1,2}$/.test(raw)) return undefined;
  const n = Number(raw);
  return n >= 1 && n <= 20 ? n : undefined;
}

function parseCampaign(formData: FormData): CampaignFields | string {
  const name = text(formData, "name");
  if (name.length < 1 || name.length > NAME_MAX) return MANAGE.nameLength(NAME_MAX);
  const typeId = text(formData, "type_id");
  if (!typeId) return MANAGE.pickType;
  const statusId = text(formData, "status_id");
  if (!statusId) return MANAGE.pickStatus;
  const tableId = text(formData, "usual_table_id");

  const priority = parseOpen(formData, "priority", "priority");
  if (typeof priority === "string") return priority;
  const general = parseOpen(formData, "general", "general");
  if (typeof general === "string") return general;
  // Sessions require priority_open_at <= general_open_at, so catch a bad pair
  // of defaults here rather than when a DM later creates a session.
  // An empty general time counts as its default; an empty priority time never
  // clashes, because the database moves it to the general one if it's later.
  const generalMinutes = general.minutes ?? openMinutes(DEFAULT_OPEN.general.days, DEFAULT_OPEN.general.time);
  if (priority.minutes !== null && priority.minutes > generalMinutes) {
    return MANAGE.priorityAfterGeneral;
  }

  const minLevel = parseLevel(formData, "start_min_level");
  const maxLevel = parseLevel(formData, "start_max_level");
  if (minLevel === undefined || maxLevel === undefined) return MANAGE.levelRange;
  if (minLevel !== null && maxLevel !== null && minLevel > maxLevel) return MANAGE.levelOrder;

  // Keep line breaks; normalise Windows ones so the length matches the database's.
  const description = (typeof formData.get("description") === "string"
    ? (formData.get("description") as string).replace(/\r\n/g, "\n").trim()
    : "");
  if (description.length > DESCRIPTION_MAX) return MANAGE.descriptionTooLong(DESCRIPTION_MAX);

  const regulars = parseRegulars(formData);
  if (typeof regulars === "string") return regulars;

  return {
    name,
    type_id: typeId,
    status_id: statusId,
    usual_table_id: tableId || null,
    priority_open_days_before: priority.days,
    priority_open_time: priority.time,
    general_open_days_before: general.days,
    general_open_time: general.time,
    start_min_level: minLevel,
    start_max_level: maxLevel,
    description: description || null,
    ...regulars,
  };
}

// Postgres error codes worth a plain sentence; anything else shows its text.
function dbError(
  error: { code?: string; message: string },
  name: string,
  fallback: string,
): string {
  switch (error.code) {
    case "23505":
      return MANAGE.duplicateName(name);
    case "23503":
    case "22P02":
      return MANAGE.badOption;
    case "42501": // RLS refused the insert (not a DM) or a column grant is missing
      return MANAGE.notYours;
    default:
      return `${fallback}: ${error.message}`;
  }
}

export async function createCampaign(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: MANAGE.signedOut };

  const fields = parseCampaign(formData);
  if (typeof fields === "string") return { ok: false, message: fields };

  // created_by is set to the caller by a trigger, and another trigger adds the
  // caller as the campaign's DM (campaign_staff). RLS refuses non-DMs.
  const { data, error } = await supabase
    .from("campaigns")
    .insert(fields)
    .select("id")
    .single<{ id: string }>();
  if (error) {
    const message =
      error.code === "42501" ? MANAGE.notDm : dbError(error, fields.name, MANAGE.createFailed);
    return { ok: false, message };
  }

  redirect(`/manage/campaigns/${data.id}?created=1`);
}

export async function updateCampaign(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: MANAGE.signedOut };

  const id = text(formData, "campaign_id");
  if (!id) return { ok: false, message: MANAGE.notYours };
  const fields = parseCampaign(formData);
  if (typeof fields === "string") return { ok: false, message: fields };

  // RLS: zero rows updated means this user doesn't manage the campaign.
  const { data, error } = await supabase
    .from("campaigns")
    .update(fields)
    .eq("id", id)
    .select("id");
  if (error) return { ok: false, message: dbError(error, fields.name, MANAGE.saveFailed) };
  if (!data?.length) return { ok: false, message: MANAGE.notYours };

  refresh();
  return { ok: true, message: MANAGE.saved };
}

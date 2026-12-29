// Reads for the DM/admin pages. Every query runs as the signed-in user, so
// row-level security decides what they can see and change; the role checks
// here only decide what to show. The database refuses anything else.
import { loadTimeFormat, type TimeFormat } from "@/lib/time/format-pref";
import { regularsAvailable, type RegularRule } from "./regulars";
import type { SupabaseClient } from "@supabase/supabase-js";

export type Role = "player" | "dm" | "admin";

export type Manager = {
  userId: string;
  role: Role;
  // Campaigns this user is staff of (DM or co-DM).
  staffOf: Set<string>;
  timeFormat: TimeFormat;
};

export type Option = { id: string; label: string };

export type CampaignSummary = {
  id: string;
  name: string;
  type_label: string;
  status_label: string;
  allows_signups: boolean;
};

export type CampaignDetail = {
  id: string;
  name: string;
  type_id: string;
  usual_table_id: string | null;
  status_id: string;
  priority_open_days_before: number | null;
  priority_open_time: string | null; // "HH:MM:SS"
  general_open_days_before: number | null;
  general_open_time: string | null;
  start_min_level: number | null;
  start_max_level: number | null;
  description: string | null;
} & RegularRule;

export type FormOptions = {
  regulars: boolean; // the database has the regulars rule
  types: Option[];
  statuses: (Option & { description: string | null; allows_signups: boolean })[];
  tables: Option[]; // "Venue · Table 1"
};

// The signed-in user's role and the campaigns they're staff of.
export async function loadManager(supabase: SupabaseClient, userId: string): Promise<Manager> {
  const [profile, staff, timeFormat] = await Promise.all([
    supabase.from("profiles").select("role").eq("id", userId).maybeSingle<{ role: Role }>(),
    supabase.from("campaign_staff").select("campaign_id").eq("profile_id", userId),
    loadTimeFormat(supabase, userId),
  ]);
  if (profile.error) throw new Error(`Couldn't load your profile: ${profile.error.message}`);
  if (staff.error) throw new Error(`Couldn't load your campaigns: ${staff.error.message}`);
  return {
    userId,
    role: profile.data?.role ?? "player",
    staffOf: new Set((staff.data ?? []).map((r) => r.campaign_id as string)),
    timeFormat,
  };
}

export function isDmOrAdmin(m: Manager): boolean {
  return m.role === "dm" || m.role === "admin";
}

// Same rule as the database: admins edit every campaign; DMs edit the ones
// they're staff of, and only while their role is dm (or admin).
export function canEditCampaign(m: Manager, campaignId: string): boolean {
  return m.role === "admin" || (m.role === "dm" && m.staffOf.has(campaignId));
}

type SummaryRow = {
  id: string;
  name: string;
  campaign_types: { label: string } | null;
  campaign_statuses: { label: string; allows_signups: boolean; sort_order: number } | null;
};

// Campaigns the user manages: every campaign for admins, their own for DMs.
export async function loadManagedCampaigns(
  supabase: SupabaseClient,
  m: Manager,
): Promise<CampaignSummary[]> {
  if (!isDmOrAdmin(m)) return [];
  let query = supabase
    .from("campaigns")
    .select("id, name, campaign_types(label), campaign_statuses(label, allows_signups, sort_order)")
    .order("name", { ascending: true });
  if (m.role !== "admin") {
    if (m.staffOf.size === 0) return [];
    query = query.in("id", [...m.staffOf]);
  }
  const { data, error } = await query.overrideTypes<SummaryRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load campaigns: ${error.message}`);
  const order = (c: SummaryRow) => c.campaign_statuses?.sort_order ?? 0;
  return (data ?? [])
    // Active campaigns first, then paused, inactive, completed (status order).
    .sort((a, b) => order(a) - order(b) || a.name.localeCompare(b.name))
    .map((c) => ({
      id: c.id,
      name: c.name,
      type_label: c.campaign_types?.label ?? "Unknown",
      status_label: c.campaign_statuses?.label ?? "Unknown",
      allows_signups: c.campaign_statuses?.allows_signups ?? false,
    }));
}

export async function loadCampaignDetail(
  supabase: SupabaseClient,
  id: string,
): Promise<CampaignDetail | null> {
  const { data, error } = await supabase
    .from("campaigns")
    .select(
      "id, name, type_id, usual_table_id, status_id, priority_open_days_before, " +
        "priority_open_time, general_open_days_before, general_open_time, " +
        "start_min_level, start_max_level, description, regular_n, regular_m",
    )
    .eq("id", id)
    .maybeSingle<CampaignDetail>();
  // A malformed id is "not found", not a crash.
  if (error) {
    if (error.code === "22P02") return null;
    throw new Error(`Couldn't load the campaign: ${error.message}`);
  }
  return data;
}

type TableRow = { id: string; name: string; sort_order: number; venues: { name: string } | null };
type StatusRow = {
  id: string;
  label: string;
  description: string | null;
  allows_signups: boolean;
};

export async function loadFormOptions(supabase: SupabaseClient): Promise<FormOptions> {
  const [regulars, types, statuses, tables] = await Promise.all([
    regularsAvailable(supabase),
    supabase.from("campaign_types").select("id, label").order("sort_order"),
    supabase
      .from("campaign_statuses")
      .select("id, label, description, allows_signups")
      .order("sort_order")
      .overrideTypes<StatusRow[], { merge: false }>(),
    supabase
      .from("game_tables")
      .select("id, name, sort_order, venues(name)")
      .overrideTypes<TableRow[], { merge: false }>(),
  ]);
  for (const r of [types, statuses, tables]) {
    if (r.error) throw new Error(`Couldn't load the form options: ${r.error.message}`);
  }
  return {
    regulars,
    types: (types.data ?? []).map((t) => ({ id: t.id as string, label: t.label as string })),
    statuses: (statuses.data ?? []).map((s) => ({
      id: s.id,
      label: s.label,
      description: s.description,
      allows_signups: s.allows_signups,
    })),
    tables: (tables.data ?? [])
      .map((t) => ({
        id: t.id,
        label: `${t.venues?.name ?? "?"} · ${t.name}`,
        venue: t.venues?.name ?? "",
        sort: t.sort_order,
      }))
      .sort((a, b) => a.venue.localeCompare(b.venue) || a.sort - b.sort || a.label.localeCompare(b.label))
      .map(({ id, label }) => ({ id, label })),
  };
}

// A campaign's DMs. Someone set back to player keeps their row but has no
// powers over the campaign; they're listed so they can be removed.
export type CampaignDm = { id: string; name: string | null; role: Role };
export type CampaignDms = {
  staff: CampaignDm[];
  // DMs and admins who could be added as co-DMs.
  candidates: { id: string; display_name: string }[];
  // False on a database without the migration (20261229041500).
  canHandOver: boolean;
};

export async function loadCampaignDms(supabase: SupabaseClient, campaignId: string): Promise<CampaignDms> {
  const [named, dms] = await Promise.all([
    supabase.rpc("list_campaign_dms", { p_campaign_id: campaignId }),
    supabase.rpc("list_dms"),
  ]);
  if (dms.error) throw new Error(`Couldn't load the DM list: ${dms.error.message}`);
  const all = (dms.data ?? []) as { id: string; display_name: string }[];
  const canHandOver = named.error?.code !== "PGRST202"; // no such function
  if (named.error && canHandOver) throw new Error(`Couldn't load the campaign's DMs: ${named.error.message}`);
  const staff = canHandOver
    ? ((named.data ?? []) as { id: string; display_name: string; role: Role }[]).map((d) => ({
        id: d.id,
        name: d.display_name,
        role: d.role,
      }))
    : await loadStaffWithoutNames(supabase, campaignId, all);
  const staffIds = new Set(staff.map((d) => d.id));
  return { staff, candidates: all.filter((d) => !staffIds.has(d.id)), canHandOver };
}

// Without that migration, only people who still have the DM role have a name.
async function loadStaffWithoutNames(
  supabase: SupabaseClient,
  campaignId: string,
  dms: { id: string; display_name: string }[],
): Promise<CampaignDm[]> {
  const { data, error } = await supabase.from("campaign_staff").select("profile_id").eq("campaign_id", campaignId);
  if (error) throw new Error(`Couldn't load the campaign's DMs: ${error.message}`);
  const names = new Map(dms.map((d) => [d.id, d.display_name]));
  return (data ?? [])
    .map((r) => r.profile_id as string)
    .map((id): CampaignDm => ({ id, name: names.get(id) ?? null, role: names.has(id) ? "dm" : "player" }))
    .sort((a, b) => (a.name ?? "~").localeCompare(b.name ?? "~"));
}

export type RoleRow = {
  id: string;
  display_name: string;
  discord_username: string | null;
  role: Role;
  archived_at: string | null;
};

// Every profile, for the admin Users pages. RLS lets only admins read others'
// profiles, so for anyone else this returns just their own row. canArchive is
// false on a database without the migration (20261229050000).
export async function loadRoleRows(
  supabase: SupabaseClient,
): Promise<{ people: RoleRow[]; canArchive: boolean }> {
  const read = (columns: string) =>
    supabase
      .from("profiles")
      .select(columns)
      .order("display_name", { ascending: true })
      .overrideTypes<RoleRow[], { merge: false }>();
  const all = await read("id, display_name, discord_username, role, archived_at");
  if (!all.error) return { people: all.data ?? [], canArchive: true };
  if (all.error.code !== "42703") throw new Error(`Couldn't load people: ${all.error.message}`); // no such column
  const old = await read("id, display_name, discord_username, role");
  if (old.error) throw new Error(`Couldn't load people: ${old.error.message}`);
  return { people: (old.data ?? []).map((p) => ({ ...p, archived_at: null })), canArchive: false };
}

export type MovableCharacter = { id: string; name: string; player_name: string };

// Characters of this campaign that have never signed up, so can still move.
// campaignId null: everyone's characters without a campaign (admins only).
// Null when this database doesn't have moving yet.
export async function loadMovableCharacters(
  supabase: SupabaseClient,
  campaignId: string | null,
): Promise<MovableCharacter[] | null> {
  const { data, error } = await supabase.rpc("list_movable_characters", { p_campaign_id: campaignId });
  if (error) {
    if (error.code === "PGRST202") return null;
    throw new Error(`Couldn't load which characters can move: ${error.message}`);
  }
  return (data ?? []) as MovableCharacter[];
}

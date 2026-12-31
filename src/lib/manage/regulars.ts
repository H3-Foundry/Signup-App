// The regulars rule on the campaign and session forms: "came to N of the last
// M sessions". Both numbers are set together or left empty (a database
// constraint too). Empty on a session = the campaign's; empty on a campaign =
// the default below.
import type { SupabaseClient } from "@supabase/supabase-js";
import { REGULARS } from "@/lib/messages";

// Same default as private.regular_status() in the database.
export const DEFAULT_RULE = { n: 3, m: 4 };
export const RULE_MAX = 20;

export type RegularRule = { regular_n: number | null; regular_m: number | null };

// The form's two numbers. {} when the form didn't show them (see
// regularsAvailable), a sentence when they're not valid.
export function parseRegulars(formData: FormData): RegularRule | Record<string, never> | string {
  if (!formData.has("regular_n") || !formData.has("regular_m")) return {};
  const n = String(formData.get("regular_n")).trim();
  const m = String(formData.get("regular_m")).trim();
  if (n === "" && m === "") return { regular_n: null, regular_m: null };
  if (n === "" || m === "") return REGULARS.pair;
  const valid = (raw: string) => /^\d{1,2}$/.test(raw) && Number(raw) >= 1 && Number(raw) <= RULE_MAX;
  if (!valid(n) || !valid(m)) return REGULARS.range(RULE_MAX);
  if (Number(n) > Number(m)) return REGULARS.order;
  return { regular_n: Number(n), regular_m: Number(m) };
}

// False on a database without the attendance migration (20261225120000): the
// forms then leave the two numbers out, so the app can be deployed first.
export async function regularsAvailable(supabase: SupabaseClient): Promise<boolean> {
  const { error } = await supabase.from("sessions").select("regular_n").limit(1);
  if (!error) return true;
  if (error.code === "42703") return false; // no such column
  throw new Error(`Couldn't load the regulars rule: ${error.message}`);
}

// One session's own numbers, or null when the database doesn't have them yet.
export async function loadSessionRule(
  supabase: SupabaseClient,
  sessionId: string,
): Promise<RegularRule | null> {
  const { data, error } = await supabase
    .from("sessions")
    .select("regular_n, regular_m")
    .eq("id", sessionId)
    .maybeSingle<RegularRule>();
  if (error) {
    if (error.code === "42703") return null;
    throw new Error(`Couldn't load the regulars rule: ${error.message}`);
  }
  return data;
}

// ---- A DM's own list of regulars ----------------------------------------------
// While anyone counts on it, it replaces attendance (private.regular_status()).

export type ListedRegular = {
  player_id: string;
  display_name: string;
  characters: string | null; // theirs in this campaign
  ends_on: string | null; // "YYYY-MM-DD", the last day it counts
  ended: boolean;
};
export type RegularCandidate = { player_id: string; display_name: string; characters: string | null };

// Null on a database without the migration (20261231200000).
export async function loadCampaignRegulars(
  supabase: SupabaseClient,
  campaignId: string,
): Promise<{ listed: ListedRegular[]; candidates: RegularCandidate[] } | null> {
  const args = { p_campaign_id: campaignId };
  const [listed, candidates] = await Promise.all([
    supabase.rpc("list_campaign_regulars", args),
    supabase.rpc("list_regular_candidates", args),
  ]);
  const error = listed.error ?? candidates.error;
  if (error?.code === "PGRST202") return null; // no such function
  if (error) throw new Error(`Couldn't load the campaign's regulars: ${error.message}`);
  return {
    listed: (listed.data ?? []) as ListedRegular[],
    candidates: (candidates.data ?? []) as RegularCandidate[],
  };
}

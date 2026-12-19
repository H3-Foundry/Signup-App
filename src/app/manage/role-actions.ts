"use server";

// Role changes (admins) and co-DM changes (a campaign's DMs and admins). Each
// goes through one database function that checks who may do it: set_role(),
// add_campaign_dm(), remove_campaign_dm(). This code only turns their refusal
// codes into sentences.
import { refresh } from "next/cache";
import { CO_DM, DB_CO_DM, DB_ROLES, ROLES, dbMessage } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

export type FormState = { ok: boolean; message: string } | null;

const ROLE_VALUES = ["player", "dm", "admin"] as const;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function signedInClient() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;
  return { supabase, userId: typeof userId === "string" ? userId : null };
}

function field(formData: FormData, key: string): string {
  const v = formData.get(key);
  return typeof v === "string" ? v.trim() : "";
}

export async function setRole(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const profileId = field(formData, "profile_id");
  const role = field(formData, "role");
  const name = field(formData, "name") || "They";
  if (!UUID_RE.test(profileId)) return { ok: false, message: ROLES.missing };
  if (!(ROLE_VALUES as readonly string[]).includes(role)) return { ok: false, message: ROLES.pickRole };

  const { error } = await supabase.rpc("set_role", { p_profile_id: profileId, p_role: role });
  if (error) return { ok: false, message: dbMessage(DB_ROLES, error.message, ROLES.saveFailed) };
  refresh();
  return { ok: true, message: ROLES.saved(name, role) };
}

export async function addCoDm(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const campaignId = field(formData, "campaign_id");
  const profileId = field(formData, "profile_id");
  if (!UUID_RE.test(campaignId)) return { ok: false, message: DB_CO_DM.CAMPAIGN_NOT_FOUND };
  if (!UUID_RE.test(profileId)) return { ok: false, message: CO_DM.pickDm };

  const { error } = await supabase.rpc("add_campaign_dm", {
    p_campaign_id: campaignId,
    p_profile_id: profileId,
  });
  if (error) return { ok: false, message: dbMessage(DB_CO_DM, error.message, CO_DM.addFailed) };
  refresh();
  return { ok: true, message: CO_DM.added };
}

export async function removeCoDm(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const campaignId = field(formData, "campaign_id");
  const profileId = field(formData, "profile_id");
  if (!UUID_RE.test(campaignId) || !UUID_RE.test(profileId)) {
    return { ok: false, message: CO_DM.removeFailed };
  }

  const { error } = await supabase.rpc("remove_campaign_dm", {
    p_campaign_id: campaignId,
    p_profile_id: profileId,
  });
  if (error) return { ok: false, message: dbMessage(DB_CO_DM, error.message, CO_DM.removeFailed) };
  refresh();
  return { ok: true, message: CO_DM.removed };
}

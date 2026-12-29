"use server";

// Role changes (admins) and co-DM changes (a campaign's DMs and admins). Each
// goes through one database function that checks who may do it: set_role(),
// add_campaign_dm(), remove_campaign_dm(), hand_over_campaign(). This code only turns their refusal
// codes into sentences.
import { refresh } from "next/cache";
import { isUuid, textField } from "@/lib/form-data";
import { CO_DM, DB_CO_DM, DB_HAND_OVER, DB_ROLES, HAND_OVER, ROLES, dbMessage } from "@/lib/messages";
import { signedInClient } from "@/lib/supabase/server";

export type FormState = { ok: boolean; message: string } | null;

// A published game that keeps someone from being set back to player.
export type RoleBlocker = {
  campaign_id: string;
  campaign_name: string;
  session_id: string;
  title: string;
  starts_at: string;
  venue_timezone: string;
  named: boolean; // false: it names nobody, and they're the campaign's only DM
};
export type RoleState = { ok: boolean; message: string; blockers?: RoleBlocker[] } | null;

const ROLE_VALUES = ["player", "dm", "admin"] as const;

export async function setRole(_prev: RoleState, formData: FormData): Promise<RoleState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const profileId = textField(formData, "profile_id");
  const role = textField(formData, "role");
  const name = textField(formData, "name") || "They";
  if (!isUuid(profileId)) return { ok: false, message: ROLES.missing };
  if (!(ROLE_VALUES as readonly string[]).includes(role)) return { ok: false, message: ROLES.pickRole };

  const { error } = await supabase.rpc("set_role", { p_profile_id: profileId, p_role: role });
  if (error?.message.includes("ROLE_HAS_SESSIONS")) {
    const { data } = await supabase.rpc("role_blockers", { p_profile_id: profileId });
    const blockers = (data ?? []) as RoleBlocker[];
    if (blockers.length > 0) return { ok: false, message: ROLES.blocked(name), blockers };
  }
  if (error) return { ok: false, message: dbMessage(DB_ROLES, error.message, ROLES.saveFailed) };
  refresh();
  return { ok: true, message: ROLES.saved(name, role) };
}

export async function addCoDm(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const campaignId = textField(formData, "campaign_id");
  const profileId = textField(formData, "profile_id");
  if (!isUuid(campaignId)) return { ok: false, message: DB_CO_DM.CAMPAIGN_NOT_FOUND };
  if (!isUuid(profileId)) return { ok: false, message: CO_DM.pickDm };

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
  const campaignId = textField(formData, "campaign_id");
  const profileId = textField(formData, "profile_id");
  if (!isUuid(campaignId) || !isUuid(profileId)) {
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

export type HandOverSession = {
  title: string;
  starts_at: string;
  venue_timezone: string;
  session_status: string;
  new_dm_place: "confirmed" | "waitlist" | null;
};

export type HandOverState = {
  ok: boolean;
  message?: string;
  // What was asked for, waiting for a yes.
  confirm?: { from: string; to: string; sessions: HandOverSession[] };
} | null;

// Asks twice: the first submit only looks up which sessions would change DM.
export async function handOver(_prev: HandOverState, formData: FormData): Promise<HandOverState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: ROLES.signedOut };
  const campaignId = textField(formData, "campaign_id");
  const from = textField(formData, "from");
  const to = textField(formData, "to");
  if (!isUuid(campaignId)) return { ok: false, message: DB_HAND_OVER.CAMPAIGN_NOT_FOUND };
  if (!isUuid(from)) return { ok: false, message: HAND_OVER.pickFrom };
  if (!isUuid(to)) return { ok: false, message: HAND_OVER.pickTo };
  const args = { p_campaign_id: campaignId, p_from: from, p_to: to };

  if (textField(formData, "confirmed") !== "yes") {
    const { data, error } = await supabase.rpc("preview_hand_over", args);
    if (error) return { ok: false, message: dbMessage(DB_HAND_OVER, error.message, HAND_OVER.previewFailed) };
    return { ok: true, confirm: { from, to, sessions: (data ?? []) as HandOverSession[] } };
  }

  const { data, error } = await supabase.rpc("hand_over_campaign", args);
  if (error) return { ok: false, message: dbMessage(DB_HAND_OVER, error.message, HAND_OVER.failed) };
  refresh();
  return { ok: true, message: HAND_OVER.done(textField(formData, "to_name") || "The new DM", Number(data ?? 0)) };
}

"use server";

// A campaign's own list of regulars. The database functions check who may
// change it; this code only turns their refusal codes into sentences.
import { refresh } from "next/cache";
import { isUuid, textField } from "@/lib/form-data";
import { DB_REGULARS_LIST, REGULARS_LIST, dbMessage } from "@/lib/messages";
import { signedInClient } from "@/lib/supabase/server";

type FormState = { ok: boolean; message: string } | null;

async function change(
  formData: FormData,
  fn: "add_campaign_regular" | "set_regular_end" | "remove_campaign_regular",
  done: string,
  failed: string,
): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: REGULARS_LIST.signedOut };
  const campaignId = textField(formData, "campaign_id");
  const playerId = textField(formData, "player_id");
  if (!isUuid(campaignId)) return { ok: false, message: DB_REGULARS_LIST.CAMPAIGN_NOT_FOUND };
  if (!isUuid(playerId)) return { ok: false, message: REGULARS_LIST.pickPlayer };
  const args: Record<string, string | null> = { p_campaign_id: campaignId, p_player_id: playerId };
  if (fn !== "remove_campaign_regular") {
    const endsOn = textField(formData, "ends_on");
    if (endsOn && !/^\d{4}-\d{2}-\d{2}$/.test(endsOn)) return { ok: false, message: REGULARS_LIST.badDate };
    args.p_ends_on = endsOn || null;
  }
  const { error } = await supabase.rpc(fn, args);
  if (error) return { ok: false, message: dbMessage(DB_REGULARS_LIST, error.message, failed) };
  refresh();
  return { ok: true, message: done };
}

export async function addRegular(_prev: FormState, formData: FormData): Promise<FormState> {
  return change(formData, "add_campaign_regular", REGULARS_LIST.added, REGULARS_LIST.addFailed);
}

export async function setRegularEnd(_prev: FormState, formData: FormData): Promise<FormState> {
  return change(formData, "set_regular_end", REGULARS_LIST.dateSaved, REGULARS_LIST.dateFailed);
}

export async function removeRegular(_prev: FormState, formData: FormData): Promise<FormState> {
  return change(formData, "remove_campaign_regular", REGULARS_LIST.removed, REGULARS_LIST.removeFailed);
}

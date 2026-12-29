"use server";

// A DM or admin moves a player's character. move_character() checks everything:
// who may, that it has never signed up, and that the campaign takes signups.
import { refresh } from "next/cache";
import { DB_MOVE_FOR_PLAYER, MOVE, PROFILE, dbMessage } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

export type MoveState = { ok: boolean; message: string } | null;

export async function moveForPlayer(_prev: MoveState, formData: FormData): Promise<MoveState> {
  const supabase = await createClient();
  const id = formData.get("character_id");
  const to = formData.get("campaign_id");
  if (typeof id !== "string" || !id) return { ok: false, message: MOVE.pickCharacter };
  if (typeof to !== "string" || !to) return { ok: false, message: MOVE.pickCampaign };

  const { error } = await supabase.rpc("move_character", {
    p_character_id: id,
    p_campaign_id: to === "none" ? null : to,
  });
  if (error) {
    return { ok: false, message: dbMessage(DB_MOVE_FOR_PLAYER, error.message, PROFILE.moveFailed) };
  }
  refresh();
  return { ok: true, message: MOVE.done };
}

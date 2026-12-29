"use server";

// Banning players and blocking characters. Both ask twice: the first submit
// only looks up which upcoming places would be lost, the second one does it.
// ban_player(), lift_ban() and set_character_dm_block() check who may do what.
import { refresh } from "next/cache";
import type { BanScope, LostPlace } from "@/lib/manage/bans";
import { BANS, DB_BANS, DB_BLOCK, dbMessage } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

export type BanState = {
  ok: boolean;
  message?: string;
  // What was asked for, waiting for a yes.
  confirm?: { target: string; name: string; coverage: string; reason: string; places: LostPlace[] };
} | null;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function signedInClient() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  return typeof data?.claims?.sub === "string" ? supabase : null;
}

function field(formData: FormData, key: string): string {
  const v = formData.get(key);
  return typeof v === "string" ? v.trim() : "";
}

// The "Banned from" choice: "global", "all_of_dm" or a campaign's id.
function parseCoverage(value: string): { p_scope: BanScope; p_campaign_id: string | null } | null {
  if (value === "global" || value === "all_of_dm") return { p_scope: value, p_campaign_id: null };
  return UUID_RE.test(value) ? { p_scope: "campaign", p_campaign_id: value } : null;
}

export async function banPlayer(_prev: BanState, formData: FormData): Promise<BanState> {
  const supabase = await signedInClient();
  if (!supabase) return { ok: false, message: BANS.signedOut };
  const target = field(formData, "player_id");
  const coverage = field(formData, "coverage");
  const reason = field(formData, "reason");
  if (!UUID_RE.test(target)) return { ok: false, message: BANS.pickPlayer };
  const where = parseCoverage(coverage);
  if (!where) return { ok: false, message: BANS.pickCoverage };
  if (reason.length > BANS.reasonMax) return { ok: false, message: DB_BANS.REASON_TOO_LONG };

  const name = field(formData, "name");
  if (field(formData, "confirmed") !== "yes") {
    const { data, error } = await supabase.rpc("preview_ban", { p_player_id: target, ...where });
    if (error) return { ok: false, message: dbMessage(DB_BANS, error.message, BANS.previewFailed) };
    return { ok: true, confirm: { target, name, coverage, reason, places: (data ?? []) as LostPlace[] } };
  }

  const { data, error } = await supabase.rpc("ban_player", {
    p_player_id: target,
    ...where,
    p_reason: reason || null,
  });
  if (error) return { ok: false, message: dbMessage(DB_BANS, error.message, BANS.banFailed) };
  refresh();
  return { ok: true, message: BANS.banned(name || "The player", Number(data ?? 0)) };
}

export async function liftBan(_prev: BanState, formData: FormData): Promise<BanState> {
  const supabase = await signedInClient();
  if (!supabase) return { ok: false, message: BANS.signedOut };
  const id = field(formData, "ban_id");
  if (!UUID_RE.test(id)) return { ok: false, message: DB_BANS.BAN_NOT_FOUND };
  const { error } = await supabase.rpc("lift_ban", { p_ban_id: id });
  if (error) return { ok: false, message: dbMessage(DB_BANS, error.message, BANS.liftFailed) };
  refresh();
  return { ok: true };
}

export async function blockCharacter(_prev: BanState, formData: FormData): Promise<BanState> {
  const supabase = await signedInClient();
  if (!supabase) return { ok: false, message: BANS.signedOut };
  const target = field(formData, "character_id");
  if (!UUID_RE.test(target)) return { ok: false, message: BANS.pickCharacter };

  const name = field(formData, "name");
  if (field(formData, "confirmed") !== "yes") {
    const { data, error } = await supabase.rpc("preview_character_block", { p_character_id: target });
    if (error) return { ok: false, message: dbMessage(DB_BLOCK, error.message, BANS.previewFailed) };
    return {
      ok: true,
      confirm: { target, name, coverage: "", reason: "", places: (data ?? []) as LostPlace[] },
    };
  }

  const { error } = await supabase.rpc("set_character_dm_block", { p_character_id: target, p_blocked: true });
  if (error) return { ok: false, message: dbMessage(DB_BLOCK, error.message, BANS.blockFailed) };
  refresh();
  return { ok: true, message: BANS.blocked(name || "The character") };
}

export async function unblockCharacter(_prev: BanState, formData: FormData): Promise<BanState> {
  const supabase = await signedInClient();
  if (!supabase) return { ok: false, message: BANS.signedOut };
  const id = field(formData, "character_id");
  if (!UUID_RE.test(id)) return { ok: false, message: DB_BLOCK.CHARACTER_NOT_FOUND };
  const { error } = await supabase.rpc("set_character_dm_block", { p_character_id: id, p_blocked: false });
  if (error) return { ok: false, message: dbMessage(DB_BLOCK, error.message, BANS.unblockFailed) };
  refresh();
  return { ok: true };
}

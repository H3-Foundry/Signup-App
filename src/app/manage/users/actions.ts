"use server";

// Archiving asks twice: the first submit only looks up what stands in the way
// (games that need another DM) or which places would be lost; the second one
// does it. archive_player() and restore_player() check who may.
import { refresh } from "next/cache";
import type { LostPlace } from "@/lib/manage/bans";
import { ARCHIVE, DB_ARCHIVE, ROLES, dbMessage } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";

// A game that needs another DM. No session = the campaign has no other DM.
export type Blocker = {
  campaign_id: string;
  campaign_name: string;
  session_id: string | null;
  title: string | null;
  starts_at: string | null;
  venue_timezone: string | null;
};

export type ArchiveState = {
  ok: boolean;
  message?: string;
  blockers?: Blocker[];
  places?: LostPlace[]; // waiting for a yes
} | null;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function target(formData: FormData) {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const id = formData.get("profile_id");
  return {
    supabase,
    signedIn: typeof data?.claims?.sub === "string",
    id: typeof id === "string" && UUID_RE.test(id) ? id : null,
  };
}

export async function archivePlayer(_prev: ArchiveState, formData: FormData): Promise<ArchiveState> {
  const { supabase, signedIn, id } = await target(formData);
  if (!signedIn) return { ok: false, message: ROLES.signedOut };
  if (!id) return { ok: false, message: DB_ARCHIVE.PLAYER_NOT_FOUND };

  if (formData.get("confirmed") !== "yes") {
    const [blockers, places] = await Promise.all([
      supabase.rpc("archive_blockers", { p_player_id: id }),
      supabase.rpc("preview_archive", { p_player_id: id }),
    ]);
    const error = blockers.error ?? places.error;
    if (error) return { ok: false, message: dbMessage(DB_ARCHIVE, error.message, ARCHIVE.previewFailed) };
    if (blockers.data?.length) return { ok: false, blockers: blockers.data as Blocker[] };
    return { ok: true, places: (places.data ?? []) as LostPlace[] };
  }

  const { error } = await supabase.rpc("archive_player", { p_player_id: id });
  if (error) return { ok: false, message: dbMessage(DB_ARCHIVE, error.message, ARCHIVE.archiveFailed) };
  refresh(); // they move to the Archived tab
  return { ok: true };
}

export async function restorePlayer(_prev: ArchiveState, formData: FormData): Promise<ArchiveState> {
  const { supabase, signedIn, id } = await target(formData);
  if (!signedIn) return { ok: false, message: ROLES.signedOut };
  if (!id) return { ok: false, message: DB_ARCHIVE.PLAYER_NOT_FOUND };
  const { error } = await supabase.rpc("restore_player", { p_player_id: id });
  if (error) return { ok: false, message: dbMessage(DB_ARCHIVE, error.message, ARCHIVE.restoreFailed) };
  refresh();
  return { ok: true };
}

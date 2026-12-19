"use server";

// Profile mutations. Each one checks the login itself (server actions can be
// called by a direct POST, not only from our forms), but the real guard is
// row-level security: the queries run as the player, so they can only touch
// the player's own profile and characters whatever this code does.
import { refresh } from "next/cache";
import { redirect } from "next/navigation";
import { boardReturnPath } from "@/lib/board/return-to";
import { createClient } from "@/lib/supabase/server";

export type FormState = { ok: boolean; message: string } | null;

const NAME_MAX = 64; // matches the length checks on profiles and characters

async function signedInClient() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  const userId = data?.claims?.sub;
  return { supabase, userId: typeof userId === "string" ? userId : null };
}

function cleanName(value: FormDataEntryValue | null): string | null {
  if (typeof value !== "string") return null;
  const name = value.trim();
  return name.length >= 1 && name.length <= NAME_MAX ? name : null;
}

// Optional text: empty means "none" (null). Too long counts as invalid.
function cleanOptional(value: FormDataEntryValue | null): string | null | undefined {
  if (value === null) return null;
  if (typeof value !== "string") return undefined;
  const text = value.trim();
  if (text === "") return null;
  return text.length <= NAME_MAX ? text : undefined;
}

const NOT_SIGNED_IN: FormState = { ok: false, message: "You're signed out. Sign in again." };

export async function updateDisplayName(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const name = cleanName(formData.get("display_name"));
  if (!name) return { ok: false, message: `Enter a name of 1 to ${NAME_MAX} characters.` };

  const { data, error } = await supabase
    .from("profiles")
    .update({ display_name: name })
    .eq("id", userId)
    .select("id");
  if (error) return { ok: false, message: `Couldn't save: ${error.message}` };
  if (!data?.length) return { ok: false, message: "Couldn't save: profile not found." };

  refresh();
  return { ok: true, message: "Saved." };
}

export async function addCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const name = cleanName(formData.get("name"));
  if (!name) return { ok: false, message: `Enter a character name of 1 to ${NAME_MAX} characters.` };
  const species = cleanOptional(formData.get("species"));
  if (species === undefined) return { ok: false, message: `Species can be at most ${NAME_MAX} characters.` };
  const campaignId = formData.get("campaign_id");
  if (typeof campaignId !== "string" || !campaignId) {
    return { ok: false, message: "Pick the campaign this character plays in." };
  }

  // owner_id defaults to the caller in the database, and RLS pins it there.
  // RLS also refuses a character with no campaign; the campaign can't be
  // changed later.
  const { error } = await supabase
    .from("characters")
    .insert({ name, species, campaign_id: campaignId });
  if (error) {
    if (error.code === "23505") {
      return { ok: false, message: `You already have a character named "${name}" in that campaign.` };
    }
    if (error.code === "23503" || error.code === "22P02") {
      return { ok: false, message: "That campaign no longer exists." };
    }
    return { ok: false, message: `Couldn't add the character: ${error.message}` };
  }

  // Came here from a session card: go straight back to it, ready to sign up.
  const back = boardReturnPath(formData.get("return_to"));
  if (back) redirect(back);

  refresh();
  return { ok: true, message: `Added ${name}.` };
}

export async function renameCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  const name = cleanName(formData.get("name"));
  if (typeof id !== "string" || !id) return { ok: false, message: "Missing character." };
  if (!name) return { ok: false, message: `Enter a name of 1 to ${NAME_MAX} characters.` };

  // A DM can read a player's character but has no update policy on it, so
  // RLS would return zero rows; owner_id here just makes that explicit.
  const { data, error } = await supabase
    .from("characters")
    .update({ name })
    .eq("id", id)
    .eq("owner_id", userId)
    .select("id");
  if (error) {
    if (error.code === "23505") {
      return { ok: false, message: `You already have a character named "${name}" in that campaign.` };
    }
    return { ok: false, message: `Couldn't rename: ${error.message}` };
  }
  if (!data?.length) return { ok: false, message: "Couldn't rename: character not found." };

  refresh();
  return { ok: true, message: "Renamed." };
}

export async function setCharacterActive(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  const active = formData.get("active");
  if (typeof id !== "string" || !id || (active !== "true" && active !== "false")) {
    return { ok: false, message: "Missing character." };
  }

  // set_character_active() checks that the caller owns the character (or runs
  // its campaign, or is an admin) and stamps who changed it and when.
  const { error } = await supabase.rpc("set_character_active", {
    p_character_id: id,
    p_active: active === "true",
  });
  if (error) {
    if (error.message.includes("CHARACTER_BLOCKED")) {
      return { ok: false, message: "A DM blocked this character, so it can't be reactivated. Contact the DM." };
    }
    if (error.message.includes("NOT_ALLOWED") || error.message.includes("CHARACTER_NOT_FOUND")) {
      return { ok: false, message: "Couldn't change it: character not found." };
    }
    return { ok: false, message: `Couldn't change it: ${error.message}` };
  }

  if (active === "true") {
    const back = boardReturnPath(formData.get("return_to"));
    if (back) redirect(back);
  }

  refresh();
  return { ok: true, message: active === "true" ? "Activated." : "Deactivated." };
}

export async function signOut() {
  const supabase = await createClient();
  await supabase.auth.signOut();
  redirect("/");
}

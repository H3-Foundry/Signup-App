"use server";

// Profile mutations. Each one checks the login itself (server actions can be
// called by a direct POST, not only from our forms), but the real guard is
// row-level security: the queries run as the player, so they can only touch
// the player's own profile and characters whatever this code does.
import { refresh } from "next/cache";
import { redirect } from "next/navigation";
import { boardReturnPath } from "@/lib/board/return-to";
import { DB_COPY, DB_MOVE, DB_SAVE_CHARACTER, DB_SET_ACTIVE, DB_TEST_MESSAGE, DISCORD_MESSAGES, PROFILE, dbMessage } from "@/lib/messages";
import { createClient } from "@/lib/supabase/server";
import { isTimeFormat } from "@/lib/time/format-pref";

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

// The campaign drop-down: "none" is no campaign (null). Undefined = not picked.
function campaignField(formData: FormData): string | null | undefined {
  const value = formData.get("campaign_id");
  if (typeof value !== "string" || !value) return undefined;
  return value === "none" ? null : value;
}

const NOT_SIGNED_IN: FormState = { ok: false, message: PROFILE.signedOut };

export async function updateDisplayName(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const name = cleanName(formData.get("display_name"));
  if (!name) return { ok: false, message: PROFILE.nameLength(NAME_MAX) };

  const { data, error } = await supabase
    .from("profiles")
    .update({ display_name: name })
    .eq("id", userId)
    .select("id");
  if (error) return { ok: false, message: `${PROFILE.saveFailed}: ${error.message}` };
  if (!data?.length) return { ok: false, message: PROFILE.profileMissing };

  refresh();
  return { ok: true, message: PROFILE.saved };
}

// 12-hour or 24-hour times across the site. The database also checks the value.
export async function updateTimeFormat(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const value = formData.get("time_format");
  if (!isTimeFormat(value)) return { ok: false, message: PROFILE.pickTimeFormat };

  const { data, error } = await supabase
    .from("profiles")
    .update({ time_format: value })
    .eq("id", userId)
    .select("id");
  if (error) return { ok: false, message: `${PROFILE.saveFailed}: ${error.message}` };
  if (!data?.length) return { ok: false, message: PROFILE.profileMissing };

  refresh();
  return { ok: true, message: PROFILE.saved };
}

// Which Discord messages to send. An unticked box isn't sent.
export async function updateMessageSettings(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const { data, error } = await supabase
    .from("profiles")
    .update({
      notify_openings: formData.get("notify_openings") === "on",
      notify_seats: formData.get("notify_seats") === "on",
      // Only when the form showed these switches (it depends on the role).
      ...(formData.has("has_reminders") && {
        notify_reminders: formData.get("notify_reminders") === "on",
      }),
      ...(formData.has("has_new_users") && {
        notify_new_users: formData.get("notify_new_users") === "on",
      }),
    })
    .eq("id", userId)
    .select("id");
  if (error) return { ok: false, message: `${PROFILE.saveFailed}: ${error.message}` };
  if (!data?.length) return { ok: false, message: PROFILE.profileMissing };

  refresh();
  return { ok: true, message: PROFILE.saved };
}

// Seat me automatically / message me overnight. An unticked box isn't sent.
export async function updateWaitlistSettings(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const { data, error } = await supabase
    .from("profiles")
    .update({
      waitlist_auto_seat: formData.get("waitlist_auto_seat") === "on",
      waitlist_overnight: formData.get("waitlist_overnight") === "on",
    })
    .eq("id", userId)
    .select("id");
  if (error) return { ok: false, message: `${PROFILE.saveFailed}: ${error.message}` };
  if (!data?.length) return { ok: false, message: PROFILE.profileMissing };

  refresh();
  return { ok: true, message: PROFILE.saved };
}

export async function addCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const name = cleanName(formData.get("name"));
  if (!name) return { ok: false, message: PROFILE.characterNameLength(NAME_MAX) };
  const species = cleanOptional(formData.get("species"));
  if (species === undefined) return { ok: false, message: PROFILE.speciesTooLong(NAME_MAX) };
  const campaignId = campaignField(formData);
  if (campaignId === undefined) return { ok: false, message: PROFILE.pickCampaign };

  // owner_id defaults to the caller in the database, and RLS pins it there.
  // RLS also refuses a campaign that isn't taking signups.
  const { error } = await supabase
    .from("characters")
    .insert({ name, species, campaign_id: campaignId });
  if (error) {
    if (error.code === "23505") {
      return { ok: false, message: PROFILE.duplicateName(name) };
    }
    if (error.code === "23503" || error.code === "22P02") {
      return { ok: false, message: PROFILE.campaignGone };
    }
    if (error.code === "42501") return { ok: false, message: PROFILE.campaignNotOpen };
    return { ok: false, message: `${PROFILE.addFailed}: ${error.message}` };
  }

  // Came here from a session card: go straight back to it, ready to sign up.
  const back = campaignId ? boardReturnPath(formData.get("return_to")) : null;
  if (back) redirect(back);

  refresh();
  return { ok: true, message: PROFILE.added(name) };
}

// Name, species and classes together. save_character() checks everything and
// saves all of it or nothing.
export async function saveCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  const name = cleanName(formData.get("name"));
  if (typeof id !== "string" || !id) return { ok: false, message: PROFILE.missingCharacter };
  if (!name) return { ok: false, message: PROFILE.characterNameLength(NAME_MAX) };
  const species = cleanOptional(formData.get("species"));
  if (species === undefined) return { ok: false, message: PROFILE.speciesTooLong(NAME_MAX) };

  // Every class row sends all three fields, so the lists line up.
  const levels = formData.getAll("class_level");
  const subclasses = formData.getAll("subclass");
  const classes = formData.getAll("class_name").map((class_name, i) => ({
    class_name,
    class_level: levels[i],
    subclass: subclasses[i],
  }));

  const { error } = await supabase.rpc("save_character", {
    p_character_id: id,
    p_name: name,
    p_species: species,
    p_classes: classes,
  });
  if (error?.code === "PGRST202") {
    // A database without save_character() yet: the name and species still save.
    if (classes.length > 0) return { ok: false, message: PROFILE.classesUnavailable };
    const plain = await supabase
      .from("characters")
      .update({ name, species })
      .eq("id", id)
      .eq("owner_id", userId);
    if (plain.error) {
      const taken = plain.error.code === "23505";
      return { ok: false, message: taken ? PROFILE.duplicateName(name) : `${PROFILE.saveFailed}: ${plain.error.message}` };
    }
  } else if (error) {
    return { ok: false, message: dbMessage(DB_SAVE_CHARACTER, error.message, PROFILE.saveFailed) };
  }

  refresh();
  return { ok: true, message: PROFILE.saved };
}

// move_character() checks who may move it, and that it has never signed up.
export async function moveCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  if (typeof id !== "string" || !id) return { ok: false, message: PROFILE.missingCharacter };
  const campaignId = campaignField(formData);
  if (campaignId === undefined) return { ok: false, message: PROFILE.pickCampaign };

  const { error } = await supabase.rpc("move_character", {
    p_character_id: id,
    p_campaign_id: campaignId,
  });
  if (error) return { ok: false, message: dbMessage(DB_MOVE, error.message, PROFILE.moveFailed) };
  refresh();
  return { ok: true, message: PROFILE.moved };
}

export async function copyCharacter(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  const name = cleanName(formData.get("name"));
  if (typeof id !== "string" || !id) return { ok: false, message: PROFILE.missingCharacter };
  if (!name) return { ok: false, message: PROFILE.characterNameLength(NAME_MAX) };
  const campaignId = campaignField(formData);
  if (campaignId === undefined) return { ok: false, message: PROFILE.pickCampaign };

  const { error } = await supabase.rpc("copy_character", {
    p_character_id: id,
    p_campaign_id: campaignId,
    p_name: name,
  });
  if (error) return { ok: false, message: dbMessage(DB_COPY, error.message, PROFILE.copyFailed) };
  refresh();
  return { ok: true, message: PROFILE.copied(name) };
}

export async function setCharacterActive(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const id = formData.get("character_id");
  const active = formData.get("active");
  if (typeof id !== "string" || !id || (active !== "true" && active !== "false")) {
    return { ok: false, message: PROFILE.missingCharacter };
  }

  // set_character_active() checks that the caller owns the character (or runs
  // its campaign, or is an admin) and stamps who changed it and when.
  const { error } = await supabase.rpc("set_character_active", {
    p_character_id: id,
    p_active: active === "true",
  });
  if (error) {
    return { ok: false, message: dbMessage(DB_SET_ACTIVE, error.message, PROFILE.changeFailed) };
  }

  if (active === "true") {
    const back = boardReturnPath(formData.get("return_to"));
    if (back) redirect(back);
  }

  refresh();
  return { ok: true, message: active === "true" ? PROFILE.activated : PROFILE.deactivated };
}

// Queues a Discord message from the bot to the player themselves. The database
// limits how often; the sender picks it up within a minute.
export async function sendTestMessage(): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return NOT_SIGNED_IN;

  const { error } = await supabase.rpc("send_test_discord_message");
  if (error) {
    return { ok: false, message: dbMessage(DB_TEST_MESSAGE, error.message, DISCORD_MESSAGES.sendFailed) };
  }
  refresh();
  return { ok: true, message: DISCORD_MESSAGES.queued };
}

export async function signOut() {
  const supabase = await createClient();
  await supabase.auth.signOut();
  redirect("/");
}

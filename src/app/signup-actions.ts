"use server";

// Sign up for a session and cancel a signup. Both go through the database
// functions claim_seat() and cancel_signup(), which check every rule and take
// or free the seat in one transaction. This code only checks the input shape
// and turns the database's error codes into plain sentences.
import { refresh } from "next/cache";
import { createClient } from "@/lib/supabase/server";

export type SignupState = { ok: boolean; message: string } | null;

const NOTE_MAX = 1000; // matches the check on signups.note_to_dm
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const CLAIM_ERRORS: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  SESSION_NOT_FOUND: "This session isn't open for signups.",
  SESSION_NOT_OPEN: "This session isn't open for signups.",
  SIGNUPS_NOT_OPEN_YET: "Signups for this session haven't opened yet.",
  SESSION_STARTED: "This session has already started.",
  CHARACTER_INVALID: "That character isn't one of your active characters.",
  CHARACTER_BLOCKED: "A DM blocked that character, so it can't sign up. Contact the DM.",
  CHARACTER_WRONG_CAMPAIGN: "That character plays in a different campaign. Pick one from this session's campaign.",
  CAMPAIGN_NOT_OPEN: "This campaign isn't taking signups right now.",
  ALREADY_SIGNED_UP: "You're already signed up for this session.",
  OVERLAPPING_SEAT:
    "You already have a seat in another session at the same time. Cancel that one first.",
  SESSION_FULL: "Sorry, this session is full. Someone took the last seat.",
};

const CANCEL_ERRORS: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  SIGNUP_NOT_FOUND: "That signup wasn't found.",
  SESSION_STARTED: "This session has started, so the signup can't be cancelled.",
  ALREADY_CANCELLED: "That signup was already cancelled.",
};

// The functions raise their code as the whole message, e.g. "SESSION_FULL".
function friendly(table: Record<string, string>, message: string, fallback: string): string {
  const code = message.trim();
  return table[code] ?? `${fallback}: ${message}`;
}

function uuidField(value: FormDataEntryValue | null): string | null {
  return typeof value === "string" && UUID.test(value) ? value : null;
}

async function signedInClient() {
  const supabase = await createClient();
  // getClaims() verifies the token. Never trust getSession() on the server.
  const { data } = await supabase.auth.getClaims();
  return { supabase, signedIn: typeof data?.claims?.sub === "string" };
}

export async function claimSeat(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, signedIn } = await signedInClient();
  if (!signedIn) return { ok: false, message: CLAIM_ERRORS.NOT_LOGGED_IN };

  const sessionId = uuidField(formData.get("session_id"));
  const characterId = uuidField(formData.get("character_id"));
  if (!sessionId) return { ok: false, message: "Missing session." };
  if (!characterId) return { ok: false, message: "Pick a character." };
  const noteRaw = formData.get("note_to_dm");
  const note = typeof noteRaw === "string" ? noteRaw.trim() : "";
  if (note.length > NOTE_MAX) {
    return { ok: false, message: `The note to the DM can be at most ${NOTE_MAX} characters.` };
  }

  const { error } = await supabase.rpc("claim_seat", {
    p_session_id: sessionId,
    p_character_id: characterId,
    p_note_to_dm: note || null,
  });
  if (error) {
    return { ok: false, message: friendly(CLAIM_ERRORS, error.message, "Couldn't sign up") };
  }

  refresh();
  return { ok: true, message: "You're in. Your seat is confirmed." };
}

export async function cancelSignup(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, signedIn } = await signedInClient();
  if (!signedIn) return { ok: false, message: CANCEL_ERRORS.NOT_LOGGED_IN };

  const signupId = uuidField(formData.get("signup_id"));
  if (!signupId) return { ok: false, message: "Missing signup." };

  const { error } = await supabase.rpc("cancel_signup", { p_signup_id: signupId });
  if (error) {
    return { ok: false, message: friendly(CANCEL_ERRORS, error.message, "Couldn't cancel") };
  }

  refresh();
  return { ok: true, message: "Cancelled. Your seat is free for someone else." };
}

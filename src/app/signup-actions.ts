"use server";

// Sign up for a session, cancel, switch, and join or leave a waitlist. Each
// goes through one database function (claim_seat() and so on), which checks
// every rule and makes the change in one transaction. This code only checks the input shape
// and turns the database's error codes into plain sentences (src/lib/messages.ts).
import { refresh } from "next/cache";
import { isUuid, textField } from "@/lib/form-data";
import {
  DB_CANCEL,
  DB_CLAIM,
  DB_JOIN_WAITLIST,
  DB_LEAVE_WAITLIST,
  DB_SWITCH,
  SIGNUP,
  dbMessage,
} from "@/lib/messages";
import { signedInClient } from "@/lib/supabase/server";

export type SignupState = { ok: boolean; message: string } | null;

const NOTE_MAX = 1000; // matches the check on signups.note_to_dm
// Someone else has the seat: the card needs redrawing.
const SEAT_GONE = ["SESSION_FULL", "SEAT_HELD", "OFFER_EXPIRED"];

function uuidField(value: FormDataEntryValue | null): string | null {
  return isUuid(value) ? value : null;
}

export async function claimSeat(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: DB_CLAIM.NOT_LOGGED_IN };

  const sessionId = uuidField(formData.get("session_id"));
  const characterId = uuidField(formData.get("character_id"));
  if (!sessionId) return { ok: false, message: SIGNUP.missingSession };
  if (!characterId) return { ok: false, message: SIGNUP.pickCharacter };
  const note = textField(formData, "note_to_dm");
  if (note.length > NOTE_MAX) {
    return { ok: false, message: SIGNUP.noteTooLong(NOTE_MAX) };
  }

  const { error } = await supabase.rpc("claim_seat", {
    p_session_id: sessionId,
    p_character_id: characterId,
    p_note_to_dm: note || null,
  });
  if (error) {
    // Redraw the card so it offers the waitlist.
    if (SEAT_GONE.includes(error.message)) refresh();
    return { ok: false, message: dbMessage(DB_CLAIM, error.message, SIGNUP.claimFailed) };
  }

  refresh();
  return { ok: true, message: SIGNUP.claimed };
}

// Give up a confirmed seat in an overlapping session and take this one, in one
// database call. If the new seat can't be taken, the old one is kept.
export async function switchSeat(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: DB_SWITCH.NOT_LOGGED_IN };

  const fromId = uuidField(formData.get("from_signup_id"));
  const sessionId = uuidField(formData.get("session_id"));
  const characterId = uuidField(formData.get("character_id"));
  if (!fromId) return { ok: false, message: SIGNUP.missingFrom };
  if (!sessionId) return { ok: false, message: SIGNUP.missingSession };
  if (!characterId) return { ok: false, message: SIGNUP.pickCharacter };
  const note = textField(formData, "note_to_dm");
  const oldNote = textField(formData, "note_to_old_dm");
  if (note.length > NOTE_MAX || oldNote.length > NOTE_MAX) {
    return { ok: false, message: SIGNUP.noteTooLong(NOTE_MAX) };
  }
  const fromTitle = formData.get("from_title");

  const seat = {
    p_from_signup_id: fromId,
    p_session_id: sessionId,
    p_character_id: characterId,
    p_note_to_dm: note || null,
  };
  const { error } = oldNote
    ? await supabase.rpc("switch_seat_with_notes", { ...seat, p_note_to_old_dm: oldNote })
    : await supabase.rpc("switch_seat", seat);
  if (error) {
    // A database without the migration (20261228210000). Nothing was switched.
    if (oldNote && error.code === "PGRST202") return { ok: false, message: SIGNUP.oldNoteUnavailable };
    if (SEAT_GONE.includes(error.message)) refresh();
    return { ok: false, message: dbMessage(DB_SWITCH, error.message, SIGNUP.switchFailed) };
  }

  refresh();
  return {
    ok: true,
    message: SIGNUP.switched(typeof fromTitle === "string" ? fromTitle : "your other session"),
  };
}

export async function cancelSignup(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: DB_CANCEL.NOT_LOGGED_IN };

  const signupId = uuidField(formData.get("signup_id"));
  if (!signupId) return { ok: false, message: SIGNUP.missingSignup };

  const note = textField(formData, "note_to_dm");
  if (note.length > NOTE_MAX) {
    return { ok: false, message: SIGNUP.noteTooLong(NOTE_MAX) };
  }

  const { error } = note
    ? await supabase.rpc("cancel_signup_with_note", { p_signup_id: signupId, p_note_to_dm: note })
    : await supabase.rpc("cancel_signup", { p_signup_id: signupId });
  if (error) {
    // A database without the migration (20261228220000). Nothing was cancelled.
    if (note && error.code === "PGRST202") return { ok: false, message: SIGNUP.cancelNoteUnavailable };
    return { ok: false, message: dbMessage(DB_CANCEL, error.message, SIGNUP.cancelFailed) };
  }

  refresh();
  return { ok: true, message: SIGNUP.cancelled };
}

// Wait for a seat in a full session.
export async function joinWaitlist(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: DB_JOIN_WAITLIST.NOT_LOGGED_IN };

  const sessionId = uuidField(formData.get("session_id"));
  const characterId = uuidField(formData.get("character_id"));
  if (!sessionId) return { ok: false, message: SIGNUP.missingSession };
  if (!characterId) return { ok: false, message: SIGNUP.pickCharacter };
  const note = textField(formData, "note_to_dm");
  if (note.length > NOTE_MAX) {
    return { ok: false, message: SIGNUP.noteTooLong(NOTE_MAX) };
  }

  const { error } = await supabase.rpc("join_waitlist", {
    p_session_id: sessionId,
    p_character_id: characterId,
    p_note_to_dm: note || null,
  });
  if (error) {
    // A seat opened in the meantime: redraw the card so it offers the signup.
    if (error.message === "SEATS_AVAILABLE") refresh();
    return { ok: false, message: dbMessage(DB_JOIN_WAITLIST, error.message, SIGNUP.joinFailed) };
  }

  refresh();
  return { ok: true, message: SIGNUP.joined };
}

export async function leaveWaitlist(_prev: SignupState, formData: FormData): Promise<SignupState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: DB_LEAVE_WAITLIST.NOT_LOGGED_IN };

  const signupId = uuidField(formData.get("signup_id"));
  if (!signupId) return { ok: false, message: SIGNUP.missingSignup };

  const { error } = await supabase.rpc("leave_waitlist", { p_signup_id: signupId });
  if (error) {
    return { ok: false, message: dbMessage(DB_LEAVE_WAITLIST, error.message, SIGNUP.leaveFailed) };
  }

  refresh();
  return { ok: true, message: SIGNUP.left };
}

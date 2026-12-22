"use client";

// The signup / cancel part of a session card. A client component only so it
// can show each action's result, a pending state and the "are you sure" step
// before cancelling. The rules are enforced by the database (claim_seat and
// cancel_signup); the server decides which state to show here.
//
// Both actions live in this one component so their result messages survive
// the refresh that follows (the card switches from the form to "you're signed
// up" and back without losing the message).
import Link from "next/link";
import { useActionState, useState } from "react";
import { BOARD_NOTICE } from "@/lib/messages";
import { cancelSignup, claimSeat, switchSeat, type SignupState } from "./signup-actions";

export type PanelMode =
  | { kind: "signed-out" }
  | { kind: "notice"; text: string; profileHref?: string }
  | {
      kind: "form";
      characters: { id: string; name: string }[];
      // Set when the player holds a confirmed seat in an overlapping session
      // that can still be given up: the button switches instead of signing up.
      switchFrom?: { signupId: string; title: string; tableName: string };
    }
  | { kind: "signed-up"; signupId: string; characterName: string; canCancel: boolean };

function Result({ state }: { state: SignupState }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "signup-ok" : "error"}>
      {state.message}
    </p>
  );
}

export function SignupPanel({ sessionId, mode }: { sessionId: string; mode: PanelMode }) {
  const [claimState, claimAction, claiming] = useActionState(claimSeat, null);
  const [cancelState, cancelAction, cancelling] = useActionState(cancelSignup, null);
  const [switchState, switchAction, switching] = useActionState(switchSeat, null);
  const [confirming, setConfirming] = useState(false);
  const [confirmingSwitch, setConfirmingSwitch] = useState(false);

  // Show only the latest result: a new action clears the other's message.
  const [last, setLast] = useState<"claim" | "cancel" | "switch" | null>(null);
  const latest =
    last === "claim" ? claimState : last === "cancel" ? cancelState : last === "switch" ? switchState : null;
  // A success message only stays while it still describes the card. After a
  // switch away from this session, its old "You're in" would be wrong, so it
  // is dropped once the card no longer shows a seat (and the reverse for a
  // cancel).
  const holdsSeat = mode.kind === "signed-up";
  const stale =
    latest?.ok === true &&
    (last === "cancel" ? holdsSeat : !holdsSeat);
  const result = stale ? null : latest;
  const from = mode.kind === "form" ? mode.switchFrom : undefined;

  return (
    <div className="signup-panel">
      {mode.kind === "signed-out" && (
        <p>
          <Link href="/login?next=/" className="btn">
            Sign in to sign up
          </Link>
        </p>
      )}

      {mode.kind === "notice" && (
        <p className="muted">
          {mode.text}
          {mode.profileHref && (
            <>
              {" "}
              <Link href={mode.profileHref}>
                Go to your profile
              </Link>
            </>
          )}
        </p>
      )}

      {mode.kind === "form" && (
        <form
          action={from ? switchAction : claimAction}
          onSubmit={() => {
            setLast(from ? "switch" : "claim");
            setConfirmingSwitch(false);
          }}
          className="stack-form"
        >
          <input type="hidden" name="session_id" value={sessionId} />
          {from && (
            <>
              <input type="hidden" name="from_signup_id" value={from.signupId} />
              <input type="hidden" name="from_title" value={from.title} />
              <p className="muted">{BOARD_NOTICE.switchIntro(from.title, from.tableName)}</p>
            </>
          )}
          {mode.characters.length === 1 ? (
            <>
              <input type="hidden" name="character_id" value={mode.characters[0].id} />
              <p>
                Playing as <strong>{mode.characters[0].name}</strong>
              </p>
            </>
          ) : (
            <>
              <label htmlFor={`char_${sessionId}`}>Character</label>
              <select id={`char_${sessionId}`} name="character_id" required defaultValue="">
                <option value="" disabled>
                  Pick a character
                </option>
                {mode.characters.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                  </option>
                ))}
              </select>
            </>
          )}
          <details className="note-field">
            <summary>Add a note for the DM (optional)</summary>
            <label htmlFor={`note_${sessionId}`} className="visually-hidden">
              Note for the DM
            </label>
            <textarea
              id={`note_${sessionId}`}
              name="note_to_dm"
              maxLength={1000}
              rows={3}
              placeholder="Only the DM sees this."
            />
          </details>
          {!from ? (
            <button type="submit" className="btn" disabled={claiming}>
              {claiming ? "Signing up…" : "Sign up"}
            </button>
          ) : confirmingSwitch ? (
            <div className="confirm-row">
              <p>{BOARD_NOTICE.switchConfirm(from.title)}</p>
              <div className="button-row">
                <button type="submit" className="btn" disabled={switching}>
                  Yes, switch
                </button>
                <button type="button" className="btn btn-secondary" onClick={() => setConfirmingSwitch(false)}>
                  Keep my current seat
                </button>
              </div>
            </div>
          ) : (
            <button
              type="button"
              className="btn"
              disabled={switching}
              onClick={(e) => {
                // Let the browser check the character pick before asking.
                if (e.currentTarget.form?.reportValidity()) setConfirmingSwitch(true);
              }}
            >
              {switching ? "Switching…" : "Switch to this session"}
            </button>
          )}
        </form>
      )}

      {mode.kind === "signed-up" && (
        <div className="stack-form">
          <p className="signed-up">
            You&apos;re signed up as <strong>{mode.characterName}</strong>.
          </p>
          {mode.canCancel &&
            (confirming ? (
              <form
                action={cancelAction}
                onSubmit={() => {
                  setLast("cancel");
                  setConfirming(false);
                }}
                className="confirm-row"
              >
                <input type="hidden" name="signup_id" value={mode.signupId} />
                <p>Give up your seat? Someone else may take it.</p>
                <div className="button-row">
                  <button type="submit" className="btn btn-danger" disabled={cancelling}>
                    Yes, cancel
                  </button>
                  <button type="button" className="btn btn-secondary" onClick={() => setConfirming(false)}>
                    Keep my seat
                  </button>
                </div>
              </form>
            ) : (
              <button
                type="button"
                className="btn btn-secondary"
                disabled={cancelling}
                onClick={() => setConfirming(true)}
              >
                {cancelling ? "Cancelling…" : "Cancel my signup"}
              </button>
            ))}
        </div>
      )}

      <Result state={result} />
    </div>
  );
}

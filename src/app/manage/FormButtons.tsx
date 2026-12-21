"use client";

// Shared buttons for the Manage forms.
// - SaveButton: greyed out until something in its form changes, and again
//   once the change is saved or undone, so it's only highlighted when there
//   is something to save.
// - ConfirmDeleteButton: every delete or remove asks first, in place (no
//   browser pop-up), with a message that names what will go.
import { useEffect, useRef, useState } from "react";

type Result = { ok: boolean; message: string } | null;

// The form's current values as one string, to compare with the saved ones.
function snapshot(form: HTMLFormElement): string {
  return JSON.stringify(
    [...new FormData(form).entries()].map(([k, v]) => [k, typeof v === "string" ? v : v.name]),
  );
}

export function SaveButton({
  label,
  pending,
  result,
  pendingLabel = "Saving…",
}: {
  label: string;
  pending: boolean;
  // The form's last result: a successful save becomes the new "unchanged".
  result: Result;
  pendingLabel?: string;
}) {
  const ref = useRef<HTMLButtonElement>(null);
  const saved = useRef<string | null>(null);
  const [dirty, setDirty] = useState(false);

  useEffect(() => {
    const form = ref.current?.form;
    if (!form) return;
    saved.current = snapshot(form);
    const check = () => setDirty(snapshot(form) !== saved.current);
    form.addEventListener("input", check);
    form.addEventListener("change", check);
    return () => {
      form.removeEventListener("input", check);
      form.removeEventListener("change", check);
    };
  }, []);

  useEffect(() => {
    const form = ref.current?.form;
    if (form && result?.ok) {
      saved.current = snapshot(form);
      setDirty(false);
    }
  }, [result]);

  return (
    <button
      ref={ref}
      type="submit"
      className={dirty || pending ? "btn" : "btn btn-secondary btn-idle"}
      disabled={pending || !dirty}
      title={dirty ? undefined : "Nothing to save yet"}
    >
      {pending ? pendingLabel : label}
    </button>
  );
}

export function ConfirmDeleteButton({
  label,
  question,
  confirmLabel,
  pending,
  pendingLabel = "Deleting…",
  ariaLabel,
}: {
  label: string; // e.g. "Delete table"
  question: string; // e.g. "Delete table "Table 3"? This can't be undone."
  confirmLabel: string; // e.g. "Yes, delete it"
  pending: boolean;
  pendingLabel?: string;
  ariaLabel?: string;
}) {
  const [asking, setAsking] = useState(false);
  if (pending) {
    return (
      <button type="button" className="btn btn-secondary" disabled>
        {pendingLabel}
      </button>
    );
  }
  if (!asking) {
    return (
      <button type="button" className="btn btn-secondary" aria-label={ariaLabel} onClick={() => setAsking(true)}>
        {label}
      </button>
    );
  }
  return (
    <div className="confirm-row" role="group" aria-label={ariaLabel}>
      <p>{question}</p>
      <div className="button-row">
        <button type="submit" className="btn btn-danger" onClick={() => setTimeout(() => setAsking(false))}>
          {confirmLabel}
        </button>
        <button type="button" className="btn btn-secondary" onClick={() => setAsking(false)}>
          Cancel
        </button>
      </div>
    </div>
  );
}

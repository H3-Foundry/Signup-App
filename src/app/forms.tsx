"use client";

// Shared by the forms: what an action answered, and submitting without a reset.
import { startTransition, useState } from "react";

export function Result({
  state,
  children,
}: {
  state: { ok: boolean; message?: string } | null;
  children?: React.ReactNode; // shown after the message
}) {
  if (!state?.message) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
      {children}
    </p>
  );
}

// Counts the successful results. As a form's key it empties the form after a
// success, and only then.
export function useSuccessCount(state: { ok: boolean } | null): number {
  const [seen, setSeen] = useState(state);
  const [count, setCount] = useState(0);
  if (state !== seen) {
    setSeen(state);
    if (state?.ok) setCount(count + 1);
  }
  return count;
}

// For onSubmit: runs the action without React's automatic form reset, so a
// refused form keeps what was typed and SaveButton's "nothing changed" check
// stays accurate. Keep action= too, for when JavaScript hasn't loaded.
export function submitWithoutReset(action: (data: FormData) => void) {
  return (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  };
}

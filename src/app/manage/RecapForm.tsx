"use client";

// The recap editor on a session's manage page. Plain text: line breaks are
// kept and shown as typed on the public pages; nothing is read as HTML.
import Link from "next/link";
import { startTransition, useActionState } from "react";
import { RECAP_MAX } from "@/lib/manage/recap";
import { updateRecap } from "./session-actions";

export function RecapForm({
  sessionId,
  campaignId,
  current,
}: {
  sessionId: string;
  campaignId: string;
  current: string;
}) {
  const [state, action, pending] = useActionState(updateRecap, null);
  return (
    // onSubmit runs the action itself so React doesn't reset the textarea
    // after a submit: on an error the DM keeps what they wrote.
    <form
      action={action}
      className="stack-form"
      onSubmit={(e) => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        startTransition(() => action(data));
      }}
    >
      <input type="hidden" name="session_id" value={sessionId} />
      <label htmlFor="recap">Recap</label>
      <p className="muted hint" id="recap_hint">
        Public: shown on the board&apos;s recent sessions and the campaign page. Plain text, line
        breaks kept. Leave empty to remove it.
      </p>
      <textarea
        id="recap"
        name="recap"
        rows={10}
        maxLength={RECAP_MAX}
        defaultValue={current}
        aria-describedby="recap_hint"
      />
      <p>
        <button type="submit" className="btn" disabled={pending}>
          {pending ? "Saving…" : "Save recap"}
        </button>
      </p>
      {state && (
        <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
          {state.message}
          {state.ok && (
            <>
              {" "}
              <Link href={`/campaigns/${campaignId}`}>See the campaign page</Link>
            </>
          )}
        </p>
      )}
    </form>
  );
}

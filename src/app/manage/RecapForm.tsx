"use client";

// The recap editor on a session's manage page. Plain text: line breaks are
// kept and shown as typed on the public pages; nothing is read as HTML.
import { LimitedTextarea } from "./LimitedTextarea";
import Link from "next/link";
import { startTransition, useActionState, useState } from "react";
import { SaveButton } from "./FormButtons";
import { RECAP_MAX } from "@/lib/manage/recap";
import { SESSION_FORM } from "@/lib/messages";
import { updateRecap } from "./session-actions";

export function RecapForm({
  sessionId,
  campaignId,
  current,
  version,
}: {
  sessionId: string;
  campaignId: string;
  current: string;
  version: string; // recapVersion() of current
}) {
  const [state, action, pending] = useActionState(updateRecap, null);
  // What this form was opened with, also after the page loads again underneath it.
  const [opened] = useState(version);
  return (
    // onSubmit runs the action itself so React doesn't reset the textarea
    // after a submit: on an error the DM keeps what they wrote.
    <form
      action={action}
      className="stack-form"
      // A reload shows what's saved: some browsers put old input back.
      autoComplete="off"
      onSubmit={(e) => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        startTransition(() => action(data));
      }}
    >
      <input type="hidden" name="session_id" value={sessionId} />
      <input type="hidden" name="version" value={state?.version ?? opened} />
      <label htmlFor="recap">Recap</label>
      <LimitedTextarea
        id="recap"
        max={RECAP_MAX}
        rows={10}
        defaultValue={current}
        hint="Public: shown on the board's recent sessions and the campaign page. Plain text, line breaks kept. Leave empty to remove it."
      />
      <p>
        <SaveButton label="Save recap" pending={pending} result={state} />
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
      {state?.stale && (
        <button type="button" className="btn btn-secondary" onClick={() => window.location.reload()}>
          {SESSION_FORM.reload}
        </button>
      )}
    </form>
  );
}

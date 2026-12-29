"use client";

// Admins replace a campaign's DM (for example when someone falls ill). The
// first submit shows which sessions change DM; the second one does it.
import { startTransition, useActionState, useState } from "react";
import { formatOpenTime } from "@/lib/board/format";
import { HAND_OVER } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { handOver, type HandOverState } from "./role-actions";

type Props = {
  campaignId: string;
  // The campaign's DMs. Someone set back to player can hand over, not take over.
  staff: { id: string; name: string; label: string; canTakeOver: boolean }[];
  others: { id: string; name: string }[];
  timeFormat: TimeFormat;
};

export function HandOverForm({ campaignId, staff, others, timeFormat }: Props) {
  const [state, action, pending] = useActionState(handOver, null);
  // The answer the user went back from: its question isn't shown again.
  const [dismissed, setDismissed] = useState<HandOverState>(null);
  const [pickedFrom, setFrom] = useState("");
  const [pickedTo, setTo] = useState("");

  // After a hand-over the lists change; don't keep someone who left them.
  const from = staff.length === 1 ? staff[0].id : staff.some((d) => d.id === pickedFrom) ? pickedFrom : "";
  const takers = [...staff.filter((d) => d.canTakeOver), ...others]
    .filter((d) => d.id !== from)
    .sort((a, b) => a.name.localeCompare(b.name));
  const to = takers.some((d) => d.id === pickedTo) ? pickedTo : "";
  const nameOf = (id: string) => [...staff, ...others].find((d) => d.id === id)?.name || "this DM";

  function submit(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault(); // no automatic reset, so a refused form keeps its values
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  }

  const asked = state !== dismissed ? state?.confirm : undefined;
  if (asked) {
    const fromName = nameOf(asked.from);
    const toName = nameOf(asked.to);
    const title = HAND_OVER.confirm(fromName, toName);
    return (
      <form action={action} onSubmit={submit} className="stack-form">
        <input type="hidden" name="campaign_id" value={campaignId} />
        <input type="hidden" name="from" value={asked.from} />
        <input type="hidden" name="to" value={asked.to} />
        <input type="hidden" name="to_name" value={toName} />
        <input type="hidden" name="confirmed" value="yes" />
        <div className="confirm-row" role="group" aria-label={title}>
          <p>
            <strong>{title}</strong>
          </p>
          <p>{HAND_OVER.leaves(fromName)}</p>
          {asked.sessions.length === 0 ? (
            <p>{HAND_OVER.movesNone(fromName)}</p>
          ) : (
            <>
              <p>{HAND_OVER.moves(toName)}</p>
              <ul className="moves-list">
                {asked.sessions.map((s) => {
                  const status = HAND_OVER.statusNote[s.session_status];
                  return (
                    <li key={`${s.title} ${s.starts_at}`}>
                      {s.title}, {formatOpenTime(s.starts_at, s.venue_timezone, timeFormat)}
                      {status && ` (${status})`}
                      {s.new_dm_place && `. ${HAND_OVER.place(toName, s.new_dm_place)}.`}
                    </li>
                  );
                })}
              </ul>
              {asked.sessions.some((s) => s.new_dm_place) && <p>{HAND_OVER.keepsPlace}</p>}
            </>
          )}
          <div className="button-row">
            <button type="submit" className="btn btn-danger" disabled={pending}>
              {pending ? "Handing over…" : "Yes, hand over"}
            </button>
            <button type="button" className="btn btn-secondary" onClick={() => setDismissed(state)} disabled={pending}>
              Go back
            </button>
          </div>
        </div>
      </form>
    );
  }

  return (
    <form action={action} onSubmit={submit} className="stack-form">
      <p className="muted hint">{HAND_OVER.hint}</p>
      <input type="hidden" name="campaign_id" value={campaignId} />
      {staff.length === 1 ? (
        <input type="hidden" name="from" value={from} />
      ) : (
        <>
          <label htmlFor="hand_over_from">Who hands over</label>
          <select id="hand_over_from" name="from" value={from} onChange={(e) => setFrom(e.target.value)} required>
            <option value="" disabled>
              Pick a DM
            </option>
            {staff.map((d) => (
              <option key={d.id} value={d.id}>
                {d.label}
              </option>
            ))}
          </select>
        </>
      )}
      <label htmlFor="hand_over_to">New DM</label>
      <select id="hand_over_to" name="to" value={to} onChange={(e) => setTo(e.target.value)} required>
        <option value="" disabled>
          Pick a DM
        </option>
        {takers.map((d) => (
          <option key={d.id} value={d.id}>
            {d.name}
          </option>
        ))}
      </select>
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Checking…" : "Hand over"}
      </button>
      {state?.message && (
        <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
          {state.message}
        </p>
      )}
    </form>
  );
}

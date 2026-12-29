"use client";

// Forms for the admin roles page and the campaign co-DM list. The database
// functions behind them decide who may do what; these only show results.
import Link from "next/link";
import { startTransition, useActionState } from "react";
import { formatOpenTime } from "@/lib/board/format";
import { CO_DM, ROLES } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { ConfirmDeleteButton, SaveButton } from "./FormButtons";
import { addCoDm, removeCoDm, setRole, type FormState } from "./role-actions";

function Result({ state }: { state: FormState }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
    </p>
  );
}

// Runs the action without React's automatic form reset, so a refused change
// keeps the picked value on screen next to the reason.
function submitWithoutReset(action: (data: FormData) => void) {
  return (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  };
}

export function RoleForm({
  profileId,
  name,
  role,
  isSelf,
  timeFormat,
}: {
  profileId: string;
  name: string;
  role: string;
  isSelf: boolean;
  timeFormat: TimeFormat;
}) {
  const [state, action, pending] = useActionState(setRole, null);
  const selectId = `role-${profileId}`;
  return (
    <form action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <input type="hidden" name="profile_id" value={profileId} />
      <input type="hidden" name="name" value={name} />
      <label htmlFor={selectId} className="sr-only">
        Role for {name}
      </label>
      <div className="inline-field">
        <select id={selectId} name="role" defaultValue={role}>
          <option value="player">Player</option>
          <option value="dm">DM</option>
          <option value="admin">Admin</option>
        </select>
        <SaveButton label="Save" pending={pending} result={state} />
      </div>
      {isSelf && role === "admin" && (
        <p className="muted hint">That&apos;s you. You can&apos;t remove the last admin.</p>
      )}
      {state?.blockers ? (
        <div role="alert">
          <p className="error">{state.message}</p>
          <ul className="moves-list">
            {state.blockers.map((b) => (
              <li key={b.session_id}>
                <Link href={`/manage/sessions/${b.session_id}`}>{b.title}</Link> (
                <Link href={`/manage/campaigns/${b.campaign_id}`}>{b.campaign_name}</Link>),{" "}
                {formatOpenTime(b.starts_at, b.venue_timezone, timeFormat)}:{" "}
                {b.named ? ROLES.blockedNamed : ROLES.blockedOnlyDm}
              </li>
            ))}
          </ul>
          <p className="muted hint">{ROLES.draftsNote}</p>
        </div>
      ) : (
        <Result state={state} />
      )}
    </form>
  );
}

export function RemoveCoDmForm({
  campaignId,
  profileId,
  label,
}: {
  campaignId: string;
  profileId: string;
  label: string;
}) {
  const [state, action, pending] = useActionState(removeCoDm, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="campaign_id" value={campaignId} />
      <input type="hidden" name="profile_id" value={profileId} />
      <ConfirmDeleteButton
        label="Remove"
        ariaLabel={`Remove ${label}`}
        question={CO_DM.removeQuestion(label)}
        confirmLabel="Yes, remove"
        pending={pending}
        pendingLabel="Removing…"
      />
      <Result state={state} />
    </form>
  );
}

export function AddCoDmForm({
  campaignId,
  candidates,
}: {
  campaignId: string;
  candidates: { id: string; display_name: string }[];
}) {
  const [state, action, pending] = useActionState(addCoDm, null);
  if (candidates.length === 0) {
    // Keep showing the last result: adding the only remaining DM empties the list.
    return (
      <>
        <Result state={state} />
        <p className="muted hint">Everyone with the DM role is already a DM here.</p>
      </>
    );
  }
  return (
    <form action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <input type="hidden" name="campaign_id" value={campaignId} />
      <label htmlFor="add_dm">Add a co-DM</label>
      <p className="muted hint" id="add_dm_hint">
        Only people with the DM role are listed. An admin can give someone the role.
      </p>
      <div className="inline-field">
        <select id="add_dm" name="profile_id" defaultValue="" required aria-describedby="add_dm_hint">
          <option value="" disabled>
            Pick a DM
          </option>
          {candidates.map((c) => (
            <option key={c.id} value={c.id}>
              {c.display_name}
            </option>
          ))}
        </select>
        <button type="submit" className="btn" disabled={pending}>
          {pending ? "Adding…" : "Add"}
        </button>
      </div>
      <Result state={state} />
    </form>
  );
}

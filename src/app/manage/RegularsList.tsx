"use client";

// A campaign's own list of regulars: who is on it, and adding someone.
import { useActionState } from "react";
import type { ListedRegular, RegularCandidate } from "@/lib/manage/regulars";
import { REGULARS_LIST } from "@/lib/messages";
import { Result, submitWithoutReset, useSuccessCount } from "../forms";
import { ConfirmDeleteButton, SaveButton } from "./FormButtons";
import { addRegular, removeRegular, setRegularEnd } from "./regulars-actions";

export function RegularsList({
  campaignId,
  listed,
  candidates,
}: {
  campaignId: string;
  listed: ListedRegular[];
  candidates: RegularCandidate[];
}) {
  return (
    <>
      <p className="muted">
        {listed.length === 0
          ? REGULARS_LIST.nobody
          : listed.every((r) => r.ended)
            ? REGULARS_LIST.allEnded
            : REGULARS_LIST.inForce}
      </p>
      {listed.length > 0 && (
        <ul className="dm-list">
          {listed.map((r) => (
            <ListedRow key={r.player_id} campaignId={campaignId} regular={r} />
          ))}
        </ul>
      )}
      <AddRegularForm campaignId={campaignId} candidates={candidates} />
    </>
  );
}

function ListedRow({ campaignId, regular: r }: { campaignId: string; regular: ListedRegular }) {
  const [state, action, pending] = useActionState(setRegularEnd, null);
  const [removeState, removeAction, removing] = useActionState(removeRegular, null);
  const dateId = `regular-end-${r.player_id}`;
  const ids = (
    <>
      <input type="hidden" name="campaign_id" value={campaignId} />
      <input type="hidden" name="player_id" value={r.player_id} />
    </>
  );
  return (
    <li>
      <span>
        <strong>{r.display_name}</strong> <span className="muted">({r.characters ?? REGULARS_LIST.noCharacter})</span>
        {r.ended && <span className="muted"> · {REGULARS_LIST.ended}</span>}
      </span>
      <form action={removeAction} onSubmit={submitWithoutReset(removeAction)}>
        {ids}
        <ConfirmDeleteButton
          label="Remove"
          ariaLabel={`Remove ${r.display_name} from the regulars`}
          question={REGULARS_LIST.removeQuestion(r.display_name)}
          confirmLabel="Yes, remove"
          pending={removing}
          pendingLabel="Removing…"
        />
        <Result state={removeState} />
      </form>
      <form action={action} onSubmit={submitWithoutReset(action)} className="regular-end">
        {ids}
        <label htmlFor={dateId}>Last day (optional)</label>
        <div className="inline-field">
          <input id={dateId} name="ends_on" type="date" defaultValue={r.ends_on ?? ""} />
          <SaveButton label="Save" pending={pending} result={state} />
        </div>
        <Result state={state} />
      </form>
    </li>
  );
}

function AddRegularForm({ campaignId, candidates }: { campaignId: string; candidates: RegularCandidate[] }) {
  const [state, action, pending] = useActionState(addRegular, null);
  const added = useSuccessCount(state);
  if (candidates.length === 0) {
    return (
      <>
        <Result state={state} />
        <p className="muted hint">{REGULARS_LIST.nobodyLeft}</p>
      </>
    );
  }
  const here = candidates.filter((c) => c.characters !== null);
  const others = candidates.filter((c) => c.characters === null);
  const option = (c: RegularCandidate) => (
    <option key={c.player_id} value={c.player_id}>
      {c.characters ? `${c.display_name} (${c.characters})` : c.display_name}
    </option>
  );
  return (
    // key: back to "Pick a player" after each one.
    <form key={added} action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <input type="hidden" name="campaign_id" value={campaignId} />
      <label htmlFor="add_regular">Add a regular</label>
      <select id="add_regular" name="player_id" defaultValue="" required>
        <option value="" disabled>
          Pick a player
        </option>
        {here.length > 0 && <optgroup label="With a character here">{here.map(option)}</optgroup>}
        {others.length > 0 && <optgroup label="No character here yet">{others.map(option)}</optgroup>}
      </select>
      <label htmlFor="add_regular_end">Last day (optional)</label>
      <input id="add_regular_end" name="ends_on" type="date" />
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Adding…" : "Add"}
      </button>
      <Result state={state} />
    </form>
  );
}

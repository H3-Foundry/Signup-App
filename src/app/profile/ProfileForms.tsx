"use client";

// The profile page's forms. Client components only so they can show each
// action's result and a pending state; the work happens in ./actions.ts.
import { useActionState } from "react";
import {
  addCharacter,
  renameCharacter,
  setCharacterActive,
  updateDisplayName,
  type FormState,
} from "./actions";
import type { CampaignOption, Character } from "@/lib/profile/data";

function Result({ state }: { state: FormState }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
    </p>
  );
}

export function DisplayNameForm({ current }: { current: string }) {
  const [state, action, pending] = useActionState(updateDisplayName, null);
  return (
    <form action={action} className="stack-form">
      <label htmlFor="display_name">Display name</label>
      <p className="muted hint" id="display_name_hint">
        Shown to other players on session rosters.
      </p>
      <div className="inline-field">
        <input
          id="display_name"
          name="display_name"
          defaultValue={current}
          required
          maxLength={64}
          autoComplete="nickname"
          aria-describedby="display_name_hint"
        />
        <button type="submit" className="btn" disabled={pending}>
          {pending ? "Saving…" : "Save"}
        </button>
      </div>
      <Result state={state} />
    </form>
  );
}

export function AddCharacterForm({ campaigns }: { campaigns: CampaignOption[] }) {
  const [state, action, pending] = useActionState(addCharacter, null);
  const open = campaigns.filter((c) => c.allows_signups);
  if (open.length === 0) {
    return <p className="muted">No campaigns are taking signups right now.</p>;
  }
  return (
    // key resets the inputs after a successful add.
    <form action={action} className="stack-form" key={state?.ok ? state.message : "form"}>
      <label htmlFor="new_name">Character name</label>
      <input id="new_name" name="name" required maxLength={64} autoComplete="off" />
      <label htmlFor="new_species">Species (optional)</label>
      <input id="new_species" name="species" maxLength={64} autoComplete="off" />
      <label htmlFor="new_campaign">Campaign</label>
      <p className="muted hint" id="new_campaign_hint">
        A character stays in the campaign you pick. To play the same character in another
        campaign, add it again there with the same name.
      </p>
      <select
        id="new_campaign"
        name="campaign_id"
        defaultValue=""
        required
        aria-describedby="new_campaign_hint"
      >
        <option value="" disabled>
          Pick a campaign
        </option>
        {open.map((c) => (
          <option key={c.id} value={c.id}>
            {c.name}
          </option>
        ))}
      </select>
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Adding…" : "Add character"}
      </button>
      <Result state={state} />
    </form>
  );
}

export function CharacterItem({
  character,
  campaign,
}: {
  character: Character;
  campaign: CampaignOption | null;
}) {
  const [renameState, renameAction, renaming] = useActionState(renameCharacter, null);
  const [activeState, activeAction, toggling] = useActionState(setCharacterActive, null);
  const c = character;
  const fieldId = `rename_${c.id}`;

  return (
    <li className={c.active ? "character" : "character is-inactive"}>
      <div className="character-head">
        <h3>{c.name}</h3>
        <span className={c.active ? "tag" : "tag tag-quiet"}>
          {c.active ? "Active" : "Inactive"}
        </span>
      </div>
      <p className="muted">
        {[
          c.species,
          c.classes_text,
          campaign
            ? campaign.allows_signups
              ? campaign.name
              : `${campaign.name} (${campaign.status_label})`
            : "No campaign",
        ]
          .filter(Boolean)
          .join(" · ")}
      </p>
      {c.dm_blocked && (
        <p className="error">
          {c.active
            ? "Blocked by the DM: this character can't be used to sign up."
            : "This character was blocked by the DM and can't be reactivated."}{" "}
          Contact the DM, or create a new character for another campaign. If you&apos;re
          reusing this character in another campaign, create it there with the same name.
        </p>
      )}

      <div className="character-actions">
        {/* A blocked character can be deactivated but not reactivated by its
            player; the database enforces this too. */}
        {!(c.dm_blocked && !c.active) && (
          <form action={activeAction}>
            <input type="hidden" name="character_id" value={c.id} />
            <input type="hidden" name="active" value={c.active ? "false" : "true"} />
            <button type="submit" className="btn btn-secondary" disabled={toggling}>
              {toggling ? "Saving…" : c.active ? "Deactivate" : "Activate"}
            </button>
          </form>
        )}
        <details>
          <summary className="btn btn-secondary">Rename</summary>
          <form action={renameAction} className="stack-form">
            <input type="hidden" name="character_id" value={c.id} />
            <label htmlFor={fieldId}>New name</label>
            <div className="inline-field">
              <input
                id={fieldId}
                name="name"
                defaultValue={c.name}
                required
                maxLength={64}
                autoComplete="off"
              />
              <button type="submit" className="btn" disabled={renaming}>
                {renaming ? "Saving…" : "Save"}
              </button>
            </div>
          </form>
        </details>
      </div>
      <Result state={renameState} />
      <Result state={activeState} />
    </li>
  );
}

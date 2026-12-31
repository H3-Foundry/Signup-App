"use client";

// DMs and admins move a character that has never signed up out of a campaign.
import { useActionState } from "react";
import type { MovableCharacter } from "@/lib/manage/data";
import { MOVE, PROFILE } from "@/lib/messages";
import { submitWithoutReset, useSuccessCount } from "../forms";
import { moveForPlayer } from "./character-actions";

type Props = {
  characters: MovableCharacter[];
  campaigns: { id: string; name: string }[];
  canRemove: boolean; // admins can also leave it without a campaign
};

export function MoveCharacterForm({ characters, campaigns, canRemove }: Props) {
  const [state, action, pending] = useActionState(moveForPlayer, null);
  const moved = useSuccessCount(state);
  return (
    <>
      {characters.length === 0 ? (
        <p className="muted">{MOVE.none}</p>
      ) : (
        <form key={moved} action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
          <label htmlFor="move_character">Character</label>
          <select id="move_character" name="character_id" defaultValue="" required>
            <option value="" disabled>
              Pick a character
            </option>
            {characters.map((c) => (
              <option key={c.id} value={c.id}>
                {c.name} ({c.player_name})
              </option>
            ))}
          </select>
          <label htmlFor="move_to">Move to</label>
          <select id="move_to" name="campaign_id" defaultValue="" required>
            <option value="" disabled>
              Pick a campaign
            </option>
            {canRemove && <option value="none">{PROFILE.noCampaign}</option>}
            {campaigns.map((c) => (
              <option key={c.id} value={c.id}>
                {c.name}
              </option>
            ))}
          </select>
          <p className="muted hint">{MOVE.hint}</p>
          <button type="submit" className="btn" disabled={pending}>
            {pending ? "Moving…" : "Move character"}
          </button>
        </form>
      )}
      {state && (
        <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
          {state.message}
        </p>
      )}
    </>
  );
}

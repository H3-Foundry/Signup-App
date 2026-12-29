"use client";

// The profile page's forms. Client components only so they can show each
// action's result and a pending state; the work happens in ./actions.ts.
import Link from "next/link";
import { startTransition, useActionState, useState, type FormEvent } from "react";
import {
  addCharacter,
  copyCharacter,
  moveCharacter,
  renameCharacter,
  sendTestMessage,
  setCharacterActive,
  updateDisplayName,
  updateMessageSettings,
  updateTimeFormat,
  updateWaitlistSettings,
  type FormState,
} from "./actions";
import type { TimeFormat } from "@/lib/time/format-pref";
import { DISCORD_MESSAGES, DISCORD_UNREACHABLE, MESSAGE_SETTINGS, PROFILE, WAITLIST_SETTINGS } from "@/lib/messages";
import { SaveButton } from "../manage/FormButtons";
import type { CampaignOption, Character, MessageSettings, TestMessage, WaitlistSettings } from "@/lib/profile/data";

// Edit forms submit through onSubmit so React doesn't reset them after each
// save; that keeps SaveButton's "nothing changed" check accurate. action=
// stays as the no-JavaScript fallback.
function submitWith(action: (data: FormData) => void) {
  return (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  };
}

// boardLink: after a success, offer the way back to the sessions, since a
// new or reactivated character is usually wanted for a signup.
function Result({ state, boardLink = false }: { state: FormState; boardLink?: boolean }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
      {state.ok && boardLink && (
        <>
          {" "}
          <Link href="/">Sign up for a session</Link>
        </>
      )}
    </p>
  );
}

export function DisplayNameForm({ current }: { current: string }) {
  const [state, action, pending] = useActionState(updateDisplayName, null);
  return (
    <form action={action} onSubmit={submitWith(action)} className="stack-form">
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
        <SaveButton label="Save" pending={pending} result={state} />
      </div>
      <Result state={state} />
    </form>
  );
}

export function TimeFormatForm({ current }: { current: TimeFormat }) {
  const [state, action, pending] = useActionState(updateTimeFormat, null);
  return (
    <form action={action} onSubmit={submitWith(action)} className="stack-form">
      <fieldset className="choice-group">
        <legend>Show times as</legend>
        <label className="choice">
          <input type="radio" name="time_format" value="12h" defaultChecked={current === "12h"} />
          12-hour (5:00 PM)
        </label>
        <label className="choice">
          <input type="radio" name="time_format" value="24h" defaultChecked={current === "24h"} />
          24-hour (17:00)
        </label>
      </fieldset>
      <p>
        <SaveButton label="Save" pending={pending} result={state} />
      </p>
      <Result state={state} />
    </form>
  );
}

export function MessageSettingsForm({ current }: { current: MessageSettings }) {
  const [state, action, pending] = useActionState(updateMessageSettings, null);
  return (
    <form action={action} onSubmit={submitWith(action)} className="stack-form">
      <fieldset className="choice-group">
        <legend>What to message you about</legend>
        <label className="choice">
          <input
            type="checkbox"
            name="notify_openings"
            defaultChecked={current.notify_openings}
            aria-describedby="openings_hint"
          />
          {MESSAGE_SETTINGS.openings}
        </label>
        <p className="muted hint" id="openings_hint">{MESSAGE_SETTINGS.openingsHint}</p>
        <label className="choice">
          <input
            type="checkbox"
            name="notify_seats"
            defaultChecked={current.notify_seats}
            aria-describedby="seats_hint"
          />
          {MESSAGE_SETTINGS.seats}
        </label>
        <p className="muted hint" id="seats_hint">{MESSAGE_SETTINGS.seatsHint}</p>
        {current.notify_reminders !== null && (
          <>
            <input type="hidden" name="has_reminders" value="1" />
            <label className="choice">
              <input
                type="checkbox"
                name="notify_reminders"
                defaultChecked={current.notify_reminders}
                aria-describedby="reminders_hint"
              />
              {MESSAGE_SETTINGS.reminders}
            </label>
            <p className="muted hint" id="reminders_hint">{MESSAGE_SETTINGS.remindersHint}</p>
          </>
        )}
        {current.notify_new_users !== null && (
          <>
            <input type="hidden" name="has_new_users" value="1" />
            <label className="choice">
              <input
                type="checkbox"
                name="notify_new_users"
                defaultChecked={current.notify_new_users}
                aria-describedby="new_users_hint"
              />
              {MESSAGE_SETTINGS.newUsers}
            </label>
            <p className="muted hint" id="new_users_hint">{MESSAGE_SETTINGS.newUsersHint}</p>
          </>
        )}
      </fieldset>
      <p>
        <SaveButton label="Save" pending={pending} result={state} />
      </p>
      <Result state={state} />
    </form>
  );
}

export function WaitlistSettingsForm({ current }: { current: WaitlistSettings }) {
  const [state, action, pending] = useActionState(updateWaitlistSettings, null);
  return (
    <form action={action} onSubmit={submitWith(action)} className="stack-form">
      <fieldset className="choice-group">
        <legend>Waitlists and overnight messages</legend>
        <label className="choice">
          <input
            type="checkbox"
            name="waitlist_auto_seat"
            defaultChecked={current.waitlist_auto_seat}
            aria-describedby="auto_seat_hint"
          />
          {WAITLIST_SETTINGS.autoSeat}
        </label>
        <p className="muted hint" id="auto_seat_hint">{WAITLIST_SETTINGS.autoSeatHint}</p>
        <label className="choice">
          <input
            type="checkbox"
            name="waitlist_overnight"
            defaultChecked={current.waitlist_overnight}
            aria-describedby="overnight_hint"
          />
          {WAITLIST_SETTINGS.overnight}
        </label>
        <p className="muted hint" id="overnight_hint">{WAITLIST_SETTINGS.overnightHint}</p>
      </fieldset>
      <p>
        <SaveButton label="Save" pending={pending} result={state} />
      </p>
      <Result state={state} />
    </form>
  );
}

function lastTestResult(last: TestMessage): { ok: boolean; text: string } {
  if (last.state === "sent") return { ok: true, text: DISCORD_MESSAGES.sent };
  if (last.state === "pending" || last.state === "sending") {
    return { ok: true, text: DISCORD_MESSAGES.waiting };
  }
  return DISCORD_UNREACHABLE.includes(last.last_error ?? "")
    ? { ok: false, text: DISCORD_MESSAGES.cantReach }
    : { ok: false, text: DISCORD_MESSAGES.notSent };
}

export function DiscordTestForm({ last }: { last: TestMessage | null }) {
  const [state, action, pending] = useActionState(sendTestMessage, null);
  const waiting = last?.state === "pending" || last?.state === "sending";
  const result = last && lastTestResult(last);
  return (
    <form action={action} className="stack-form">
      <p className="muted hint">{DISCORD_MESSAGES.intro}</p>
      <p>
        <button type="submit" className="btn btn-secondary" disabled={pending}>
          {pending ? "Sending…" : "Send me a test message"}
        </button>
      </p>
      <Result state={state} />
      {/* Right after a tap, "On its way" already says it. */}
      {result && !(state?.ok && waiting) && (
        <p className={result.ok ? "muted" : "error"}>{result.text}</p>
      )}
    </form>
  );
}

export function AddCharacterForm({
  campaigns,
  canBeWithoutCampaign,
  defaultCampaignId = "",
  returnTo = null,
}: {
  campaigns: CampaignOption[];
  canBeWithoutCampaign: boolean;
  defaultCampaignId?: string;
  // Set when the player came from a session card: after adding, the action
  // sends them back there.
  returnTo?: string | null;
}) {
  const [state, action, pending] = useActionState(addCharacter, null);
  const open = campaigns.filter((c) => c.allows_signups);
  if (open.length === 0 && !canBeWithoutCampaign) {
    return <p className="muted">No campaigns are taking signups right now.</p>;
  }
  return (
    // key resets the inputs after a successful add.
    <form action={action} className="stack-form" key={state?.ok ? state.message : "form"}>
      {returnTo && <input type="hidden" name="return_to" value={returnTo} />}
      <label htmlFor="new_name">Character name</label>
      <input id="new_name" name="name" required maxLength={64} autoComplete="off" />
      <label htmlFor="new_species">Species (optional)</label>
      <input id="new_species" name="species" maxLength={64} autoComplete="off" />
      <label htmlFor="new_campaign">Campaign</label>
      <p className="muted hint" id="new_campaign_hint">
        {PROFILE.campaignHint}
      </p>
      <select
        id="new_campaign"
        name="campaign_id"
        defaultValue={open.some((c) => c.id === defaultCampaignId) ? defaultCampaignId : canBeWithoutCampaign ? "none" : ""}
        required
        aria-describedby="new_campaign_hint"
      >
        {canBeWithoutCampaign ? (
          <option value="none">{PROFILE.noCampaign}</option>
        ) : (
          <option value="" disabled>
            Pick a campaign
          </option>
        )}
        {open.map((c) => (
          <option key={c.id} value={c.id}>
            {c.name}
          </option>
        ))}
      </select>
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Adding…" : "Add character"}
      </button>
      <Result state={state} boardLink />
    </form>
  );
}

export function CharacterItem({
  character,
  campaign,
  openCampaigns,
  canMove,
  copyName,
  returnTo = null,
}: {
  character: Character;
  campaign: CampaignOption | null;
  // Campaigns taking signups: where a character can move or be copied to.
  openCampaigns: CampaignOption[];
  canMove: boolean;
  copyName: string | null; // the suggested name, or null = can't be copied
  returnTo?: string | null;
}) {
  const [renameState, renameAction, renaming] = useActionState(renameCharacter, null);
  const [activeState, activeAction, toggling] = useActionState(setCharacterActive, null);
  const [moveState, moveAction, moving] = useActionState(moveCharacter, null);
  const [copyState, copyAction, copying] = useActionState(copyCharacter, null);
  // Only the last action's result is shown, below the buttons.
  const [last, setLast] = useState<"rename" | "active" | "move" | "copy" | null>(null);
  const [shown, busy] =
    last === "rename" ? [renameState, renaming]
    : last === "active" ? [activeState, toggling]
    : last === "move" ? [moveState, moving]
    : last === "copy" ? [copyState, copying]
    : [null, false];
  const c = character;
  // One panel open at a time. Each panel's key changes when its action works,
  // which closes it.
  const panels = `panels_${c.id}`;
  const fieldId = `rename_${c.id}`;

  return (
    <li className={c.active ? "character" : "character is-inactive"}>
      <div className="character-head">
        {/* The campaign sits in the name line: the same character name can
            exist in several campaigns, each its own character. */}
        <h3>
          {c.name}{" "}
          <span className="character-campaign">
            {campaign
              ? `in ${campaign.name}${campaign.allows_signups ? "" : ` (${campaign.status_label})`}`
              : "(no campaign)"}
          </span>
        </h3>
        <span className={c.active ? "tag" : "tag tag-quiet"}>
          {c.active ? "Active" : "Inactive"}
        </span>
      </div>
      {(c.species || c.classes_text) && (
        <p className="muted">{[c.species, c.classes_text].filter(Boolean).join(" · ")}</p>
      )}
      {c.dm_blocked && (
        <p className="error">
          {c.active ? PROFILE.blockedActive : PROFILE.blockedInactive} {PROFILE.blockedHelp}
        </p>
      )}

      <div className="character-actions">
        {/* A blocked character can be deactivated but not reactivated by its
            player; the database enforces this too. */}
        {!(c.dm_blocked && !c.active) && (
          <form action={activeAction} onSubmit={() => setLast("active")}>
            <input type="hidden" name="character_id" value={c.id} />
            <input type="hidden" name="active" value={c.active ? "false" : "true"} />
            {returnTo && <input type="hidden" name="return_to" value={returnTo} />}
            <button type="submit" className="btn btn-secondary" disabled={toggling}>
              {toggling ? "Saving…" : c.active ? "Deactivate" : "Activate"}
            </button>
          </form>
        )}
        <details name={panels} key={`rename ${c.name}`}>
          <summary className="btn btn-secondary">Rename</summary>
          <form
            action={renameAction}
            onSubmit={(e) => {
              setLast("rename");
              submitWith(renameAction)(e);
            }}
            className="stack-form"
          >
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
              <SaveButton label="Save" pending={renaming} result={renameState} />
            </div>
          </form>
        </details>
        {canMove && (
          <details name={panels} key={`move ${c.campaign_id}`}>
            <summary className="btn btn-secondary">Move</summary>
            <form action={moveAction} onSubmit={() => setLast("move")} className="stack-form">
              <input type="hidden" name="character_id" value={c.id} />
              <label htmlFor={`move_${c.id}`}>Move to</label>
              <select id={`move_${c.id}`} name="campaign_id" defaultValue="" required>
                <option value="" disabled>
                  Pick a campaign
                </option>
                {c.campaign_id && <option value="none">{PROFILE.noCampaign}</option>}
                {openCampaigns
                  .filter((o) => o.id !== c.campaign_id)
                  .map((o) => (
                    <option key={o.id} value={o.id}>
                      {o.name}
                    </option>
                  ))}
              </select>
              <button type="submit" className="btn" disabled={moving}>
                {moving ? "Moving…" : "Move character"}
              </button>
            </form>
          </details>
        )}
        {copyName !== null && (
          <details name={panels} key={copyName}>
            <summary className="btn btn-secondary">Copy</summary>
            <form action={copyAction} onSubmit={() => setLast("copy")} className="stack-form">
              <input type="hidden" name="character_id" value={c.id} />
              <label htmlFor={`copy_name_${c.id}`}>Name of the copy</label>
              <input
                id={`copy_name_${c.id}`}
                name="name"
                defaultValue={copyName}
                required
                maxLength={64}
                autoComplete="off"
              />
              <label htmlFor={`copy_to_${c.id}`}>Campaign</label>
              <select id={`copy_to_${c.id}`} name="campaign_id" defaultValue="none">
                <option value="none">{PROFILE.noCampaign}</option>
                {openCampaigns.map((o) => (
                  <option key={o.id} value={o.id}>
                    {o.name}
                  </option>
                ))}
              </select>
              <button type="submit" className="btn" disabled={copying}>
                {copying ? "Copying…" : "Copy character"}
              </button>
            </form>
          </details>
        )}
      </div>
      {!busy && <Result state={shown} boardLink={shown?.message === PROFILE.activated} />}
    </li>
  );
}

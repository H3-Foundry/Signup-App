"use client";

// Forms for Manage > Bans. Banning and blocking first show which upcoming
// places the player loses, and need a second click.
import { startTransition, useActionState, useState } from "react";
import { formatOpenTime } from "@/lib/board/format";
import type { LostPlace } from "@/lib/manage/bans";
import { BANS } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { ConfirmDeleteButton } from "../FormButtons";
import { LimitedTextarea } from "../LimitedTextarea";
import { banPlayer, blockCharacter, liftBan, unblockCharacter, type BanState } from "./actions";

type Choice = { id: string; label: string };

function Result({ state }: { state: BanState }) {
  if (!state?.message) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
    </p>
  );
}

// Without React's automatic form reset, so a refused form keeps its values.
function submitWithoutReset(action: (data: FormData) => void) {
  return (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  };
}

function Confirm({
  title,
  places,
  timeFormat,
  yes,
  pending,
  onBack,
}: {
  title: string;
  places: LostPlace[];
  timeFormat: TimeFormat;
  yes: string;
  pending: boolean;
  onBack: () => void;
}) {
  return (
    <div className="confirm-row" role="group" aria-label={title}>
      <p>
        <strong>{title}</strong>
      </p>
      {places.length > 0 ? (
        <>
          <p>{BANS.losesPlaces}</p>
          <ul className="moves-list">
            {places.map((p) => (
              <li key={`${p.title} ${p.starts_at}`}>
                {p.title}, {formatOpenTime(p.starts_at, p.venue_timezone, timeFormat)}
                {p.signup_status === "waitlist" && " (waitlist)"}
              </li>
            ))}
          </ul>
        </>
      ) : (
        <p>{BANS.losesNothing}</p>
      )}
      <div className="button-row">
        <button type="submit" className="btn btn-danger" disabled={pending}>
          {pending ? "Saving…" : yes}
        </button>
        <button type="button" className="btn btn-secondary" onClick={onBack} disabled={pending}>
          Go back
        </button>
      </div>
    </div>
  );
}

export function BanPlayerForm({
  players,
  coverage,
  timeFormat,
}: {
  players: (Choice & { name: string })[];
  coverage: Choice[];
  timeFormat: TimeFormat;
}) {
  const [state, action, pending] = useActionState(banPlayer, null);
  // The answer the user went back from: its question isn't shown again.
  const [dismissed, setDismissed] = useState<BanState>(null);
  const [player, setPlayer] = useState("");
  const [where, setWhere] = useState(coverage.length === 1 ? coverage[0].id : "");
  const asked = state !== dismissed ? state?.confirm : undefined;
  const done = state?.ok && !state.confirm;

  if (asked) {
    const place = coverage.find((c) => c.id === asked.coverage)?.label ?? "";
    return (
      <form
        action={action}
        onSubmit={(e) => {
          submitWithoutReset(action)(e);
          setPlayer(""); // the form starts empty again afterwards
        }}
        className="stack-form"
      >
        <input type="hidden" name="player_id" value={asked.target} />
        <input type="hidden" name="name" value={asked.name} />
        <input type="hidden" name="coverage" value={asked.coverage} />
        <input type="hidden" name="reason" value={asked.reason} />
        <input type="hidden" name="confirmed" value="yes" />
        <Confirm
          title={BANS.confirmBan(asked.name, place)}
          places={asked.places}
          timeFormat={timeFormat}
          yes="Yes, ban this player"
          pending={pending}
          onBack={() => setDismissed(state)}
        />
      </form>
    );
  }
  // After "Go back", the reason typed before is still there.
  const reason = state?.confirm?.reason ?? "";
  return (
    <form action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <label htmlFor="player_id">Player</label>
      <select id="player_id" name="player_id" value={player} onChange={(e) => setPlayer(e.target.value)} required>
        <option value="" disabled>
          Pick a player
        </option>
        {players.map((p) => (
          <option key={p.id} value={p.id}>
            {p.label}
          </option>
        ))}
      </select>
      <input type="hidden" name="name" value={players.find((p) => p.id === player)?.name ?? ""} />
      <label htmlFor="coverage">Banned from</label>
      <select id="coverage" name="coverage" value={where} onChange={(e) => setWhere(e.target.value)} required>
        <option value="" disabled>
          Pick one
        </option>
        {coverage.map((c) => (
          <option key={c.id} value={c.id}>
            {c.label}
          </option>
        ))}
      </select>
      <label htmlFor="reason">Reason (optional)</label>
      <LimitedTextarea
        id="reason"
        max={BANS.reasonMax}
        defaultValue={reason}
        rows={2}
        hint={where === "global" ? BANS.reasonGlobal : BANS.reasonOwn}
      />
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Checking…" : "Ban player"}
      </button>
      {(done || !state?.ok) && <Result state={state} />}
    </form>
  );
}

export function BlockCharacterForm({
  campaigns,
  timeFormat,
}: {
  campaigns: { name: string; characters: Choice[] }[];
  timeFormat: TimeFormat;
}) {
  const [state, action, pending] = useActionState(blockCharacter, null);
  const [dismissed, setDismissed] = useState<BanState>(null);
  const [character, setCharacter] = useState("");
  const asked = state !== dismissed ? state?.confirm : undefined;
  const done = state?.ok && !state.confirm;

  if (asked) {
    return (
      <form action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
        <input type="hidden" name="character_id" value={asked.target} />
        <input type="hidden" name="name" value={asked.name} />
        <input type="hidden" name="confirmed" value="yes" />
        <Confirm
          title={BANS.confirmBlock(asked.name)}
          places={asked.places}
          timeFormat={timeFormat}
          yes="Yes, block this character"
          pending={pending}
          onBack={() => setDismissed(state)}
        />
      </form>
    );
  }
  const all = campaigns.flatMap((c) => c.characters);
  // Once blocked, a character leaves the list; don't keep it picked.
  const picked = all.find((c) => c.id === character);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <label htmlFor="character_id">Character</label>
      <select
        id="character_id"
        name="character_id"
        value={picked ? character : ""}
        onChange={(e) => setCharacter(e.target.value)}
        required
      >
        <option value="" disabled>
          Pick a character
        </option>
        {campaigns.map((c) => (
          <optgroup key={c.name} label={c.name}>
            {c.characters.map((ch) => (
              <option key={ch.id} value={ch.id}>
                {ch.label}
              </option>
            ))}
          </optgroup>
        ))}
      </select>
      <input type="hidden" name="name" value={picked?.label ?? ""} />
      <button type="submit" className="btn" disabled={pending}>
        {pending ? "Checking…" : "Block character"}
      </button>
      {(done || !state?.ok) && <Result state={state} />}
    </form>
  );
}

export function LiftBanForm({ banId, name, where }: { banId: string; name: string; where: string }) {
  const [state, action, pending] = useActionState(liftBan, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="ban_id" value={banId} />
      <ConfirmDeleteButton
        label="Lift ban"
        ariaLabel={`Lift ban: ${name}, ${where}`}
        question={BANS.confirmLift(name)}
        confirmLabel="Yes, lift the ban"
        pending={pending}
        pendingLabel="Lifting…"
      />
      <Result state={state} />
    </form>
  );
}

export function UnblockForm({ characterId, name }: { characterId: string; name: string }) {
  const [state, action, pending] = useActionState(unblockCharacter, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="character_id" value={characterId} />
      <ConfirmDeleteButton
        label="Unblock"
        ariaLabel={`Unblock ${name}`}
        question={BANS.confirmUnblock(name)}
        confirmLabel="Yes, unblock"
        pending={pending}
        pendingLabel="Unblocking…"
      />
      <Result state={state} />
    </form>
  );
}

"use client";

// Who came to a session. Nothing is chosen in advance: having a seat doesn't
// count as coming. The database refuses a save that leaves out someone who
// had a seat.
import { startTransition, useActionState, useState } from "react";
import { Result, submitWithoutReset } from "../forms";
import type { AttendancePerson } from "@/lib/manage/attendance";
import { ATTENDANCE } from "@/lib/messages";
import { ConfirmDeleteButton } from "./FormButtons";
import { markDidntHappen, saveAttendance } from "./session-actions";

type Marks = Record<string, "came" | "absent">;

function initialMarks(people: AttendancePerson[]): Marks {
  return Object.fromEntries(
    people.filter((p) => p.came !== null).map((p) => [p.player_id, p.came ? "came" : "absent"]),
  );
}

// Order-independent, to compare with what was last saved.
const key = (marks: Marks, guests: string) =>
  JSON.stringify([Object.entries(marks).sort(), Number(guests || 0)]);

export function AttendanceForm({
  sessionId,
  people,
  marked,
  guests: savedGuests,
}: {
  sessionId: string;
  people: AttendancePerson[];
  marked: boolean; // attendance has been saved before
  guests: number | null; // null = this database can't store it
}) {
  const [marks, setMarks] = useState<Marks>(() => initialMarks(people));
  const [guests, setGuests] = useState(String(savedGuests ?? 0));
  // Null until the first save: then even "nobody came" is something to save.
  const [saved, setSaved] = useState(() => (marked ? key(initialMarks(people), guests) : null));
  // What the last save sent: its result is hidden once the marks change.
  const [sent, setSent] = useState("");
  const [state, action, pending] = useActionState(
    async (prev: Awaited<ReturnType<typeof saveAttendance>>, data: FormData) => {
      const result = await saveAttendance(prev, data);
      if (result?.ok) setSaved(key(marks, guests));
      return result;
    },
    null,
  );

  const listed = people.filter((p) => p.had_seat || marks[p.player_id]);
  const others = people.filter((p) => !p.had_seat && !marks[p.player_id]);
  const left = listed.filter((p) => !marks[p.player_id]).length;
  const current = key(marks, guests);
  // Not marked yet: nothing to save until someone is marked or there is nobody to mark.
  const dirty = saved === null ? left === 0 || Object.keys(marks).length > 0 : current !== saved;

  const mark = (id: string, value: "came" | "absent") => setMarks((m) => ({ ...m, [id]: value }));
  const remove = (id: string) =>
    setMarks((m) => Object.fromEntries(Object.entries(m).filter(([k]) => k !== id)));

  return (
    <form
      action={action}
      className="stack-form"
      onSubmit={(e) => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        setSent(current);
        startTransition(() => action(data));
      }}
    >
      <input type="hidden" name="session_id" value={sessionId} />
      <p className="muted hint">{ATTENDANCE.hint}</p>
      {listed.length === 0 && <p className="muted">{ATTENDANCE.nobodyListed}</p>}
      <ul className="attendance-list">
        {listed.map((p) => (
          <li key={p.player_id}>
            <fieldset className="choice-group" disabled={pending}>
              <legend>
                {p.display_name}
                {p.character_names && <span className="character-campaign"> · {p.character_names}</span>}
              </legend>
              <div className="attendance-choices">
                {(["came", "absent"] as const).map((value) => (
                  <label key={value} className="choice">
                    <input
                      type="radio"
                      name={`mark_${p.player_id}`}
                      value={value}
                      checked={marks[p.player_id] === value}
                      onChange={() => mark(p.player_id, value)}
                    />
                    {value === "came" ? "Came" : "Didn't come"}
                  </label>
                ))}
                {!p.had_seat && (
                  <button
                    type="button"
                    className="btn btn-secondary"
                    aria-label={`Remove ${p.display_name}`}
                    onClick={() => remove(p.player_id)}
                  >
                    Remove
                  </button>
                )}
              </div>
            </fieldset>
          </li>
        ))}
      </ul>
      {others.length > 0 && (
        <>
          <label htmlFor="add_player">Add someone who came without signing up</label>
          <select
            id="add_player"
            value=""
            disabled={pending}
            onChange={(e) => e.target.value && mark(e.target.value, "came")}
          >
            <option value="">Pick a player</option>
            {others.map((p) => (
              <option key={p.player_id} value={p.player_id}>
                {p.display_name}
                {p.character_names && ` (${p.character_names})`}
              </option>
            ))}
          </select>
        </>
      )}
      {savedGuests === null ? (
        <p className="muted hint">{ATTENDANCE.newPlayer}</p>
      ) : (
        <>
          <label htmlFor="guests">{ATTENDANCE.guests}</label>
          <input
            id="guests"
            name="guests"
            type="number"
            inputMode="numeric"
            min={0}
            max={50}
            className="short-number"
            value={guests}
            disabled={pending}
            aria-describedby="guests_hint"
            onChange={(e) => setGuests(e.target.value)}
          />
          <p className="muted hint" id="guests_hint">{ATTENDANCE.guestsHint}</p>
        </>
      )}
      {left > 0 && <p className="muted hint">{ATTENDANCE.left(left)}</p>}
      <p>
        <button
          type="submit"
          className={dirty || pending ? "btn" : "btn btn-secondary btn-idle"}
          disabled={pending || !dirty}
          title={dirty ? undefined : "Nothing to save yet"}
        >
          {pending ? "Saving…" : "Save attendance"}
        </button>
      </p>
      {state && !pending && current === sent && (
        <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
          {state.message}
        </p>
      )}
    </form>
  );
}

// For a game that is over and not marked: cancels it, then goes to the Manage
// page, where the other unmarked games are.
export function DidntHappenForm({ sessionId }: { sessionId: string }) {
  const [state, action, pending] = useActionState(markDidntHappen, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="session_id" value={sessionId} />
      <ConfirmDeleteButton
        label={ATTENDANCE.didntHappen}
        question={ATTENDANCE.didntHappenQuestion}
        confirmLabel={ATTENDANCE.didntHappenConfirm}
        pending={pending}
        pendingLabel="Saving…"
      />
      <Result state={state} />
    </form>
  );
}

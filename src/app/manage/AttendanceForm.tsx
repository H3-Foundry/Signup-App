"use client";

// Who came to a session. Nothing is chosen in advance: having a seat doesn't
// count as coming. The database refuses a save that leaves out someone who
// had a seat.
import { startTransition, useActionState, useState } from "react";
import type { AttendancePerson } from "@/lib/manage/attendance";
import { ATTENDANCE } from "@/lib/messages";
import { saveAttendance } from "./session-actions";

type Marks = Record<string, "came" | "absent">;

function initialMarks(people: AttendancePerson[]): Marks {
  return Object.fromEntries(
    people.filter((p) => p.came !== null).map((p) => [p.player_id, p.came ? "came" : "absent"]),
  );
}

// Order-independent, to compare with what was last saved.
const key = (marks: Marks) => JSON.stringify(Object.entries(marks).sort());

export function AttendanceForm({ sessionId, people }: { sessionId: string; people: AttendancePerson[] }) {
  const [marks, setMarks] = useState<Marks>(() => initialMarks(people));
  const [saved, setSaved] = useState(() => key(initialMarks(people)));
  // What the last save sent: its result is hidden once the marks change.
  const [sent, setSent] = useState("");
  const [state, action, pending] = useActionState(
    async (prev: Awaited<ReturnType<typeof saveAttendance>>, data: FormData) => {
      const result = await saveAttendance(prev, data);
      if (result?.ok) setSaved(key(marks));
      return result;
    },
    null,
  );

  const listed = people.filter((p) => p.had_seat || marks[p.player_id]);
  const others = people.filter((p) => !p.had_seat && !marks[p.player_id]);
  const left = listed.filter((p) => !marks[p.player_id]).length;
  const dirty = key(marks) !== saved;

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
        setSent(key(marks));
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
      <p className="muted hint">{ATTENDANCE.newPlayer}</p>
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
      {state && !pending && key(marks) === sent && (
        <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
          {state.message}
        </p>
      )}
    </form>
  );
}

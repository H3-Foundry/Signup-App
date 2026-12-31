"use client";

// One form for creating and editing a session. Dates and times are the
// venue's local wall-clock time; the action converts them. The database
// decides who may save what.
import { LimitedTextarea } from "./LimitedTextarea";
import { formatOpenTime } from "@/lib/board/format";
import { formatClock, type TimeFormat } from "@/lib/time/format-pref";
import { startTransition, useActionState, useState } from "react";
import { SaveButton } from "./FormButtons";
import { RegularsFields } from "./RegularsFields";
import { DEFAULT_RULE, type RegularRule } from "@/lib/manage/regulars";
import { CLASH, LOWER_CAP, REGULARS, SESSION_FORM } from "@/lib/messages";
import { createSession, updateSession, type Clashes, type FormState, type SeatMoves } from "./session-actions";
import type { DmOption, TableOption } from "@/lib/manage/sessions";

export type SessionFormValues = {
  title: string;
  date: string; // "2026-12-20"
  start_time: string; // "17:00"
  end_time: string;
  table_id: string;
  seat_cap: number | null;
  min_level: number | null;
  max_level: number | null;
  description: string;
  dm_id: string;
  status: "draft" | "published" | "cancelled";
  general_open_at: string; // "2026-12-20T10:01" or ""
  priority_open_at: string;
};

function Result({ state }: { state: FormState }) {
  if (!state?.message) return null;
  return (
    <>
      <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
        {state.message}
      </p>
      {state.stale && (
        <button type="button" className="btn btn-secondary" onClick={() => window.location.reload()}>
          {SESSION_FORM.reload}
        </button>
      )}
    </>
  );
}

// What the DM has to OK before saving: who loses their seat under a lower cap,
// and who'd have seats in two games at once. The button sends exactly this
// list back.
function ConfirmChanges({
  moves,
  clashes,
  confirmKey,
  timeFormat,
  pending,
  onCancel,
}: {
  moves?: SeatMoves;
  clashes?: Clashes;
  confirmKey: string;
  timeFormat: TimeFormat;
  pending: boolean;
  onCancel: () => void;
}) {
  const n = moves?.players.length ?? 0;
  return (
    <div className="confirm-row return-note" role="group" aria-labelledby="confirm-title">
      <div id="confirm-title" role="status">
        {clashes && (
          <p>
            <strong>{CLASH.title}</strong>
          </p>
        )}
        {moves && (
          <p>
            <strong>{LOWER_CAP.title(moves.cap, n)}</strong>
          </p>
        )}
      </div>
      {clashes && (
        <>
          <ul className="moves-list">
            {clashes.sessions.map((c) => (
              <li key={c.sessionId}>
                <strong>{c.title}</strong> ({c.campaign}), {formatOpenTime(c.startsAt, c.timezone, timeFormat)}.{" "}
                {CLASH.explain(c.players)}
              </li>
            ))}
          </ul>
          <p>{CLASH.what}</p>
        </>
      )}
      {moves && (
        <>
          {clashes && <p>{LOWER_CAP.title(moves.cap, n)}:</p>}
          <ol className="moves-list">
            {moves.players.map((p) => (
              <li key={p.signupId}>
                {p.name} ({p.character})
              </li>
            ))}
          </ol>
          <p>{LOWER_CAP.explain(n)}</p>
        </>
      )}
      <p>{moves?.restSaved ? LOWER_CAP.restSaved : LOWER_CAP.nothingYet}</p>
      <div className="button-row">
        <button type="submit" className="btn btn-danger" name="confirm" value={confirmKey} disabled={pending}>
          {pending ? "Saving…" : moves ? LOWER_CAP.confirm(n) : CLASH.confirm}
        </button>
        <button type="button" className="btn btn-secondary" disabled={pending} onClick={onCancel}>
          {LOWER_CAP.keep}
        </button>
      </div>
    </div>
  );
}

// Quarter-hour times, "00:00" to "23:45". A dropdown rather than
// <input type="time" step>, because phone pickers ignore the step.
const QUARTERS: string[] = Array.from({ length: 96 }, (_, i) => {
  const h = String(Math.floor(i / 4)).padStart(2, "0");
  const m = String((i % 4) * 15).padStart(2, "0");
  return `${h}:${m}`;
});

function TimeSelect({ name, value, timeFormat }: { name: string; value: string; timeFormat: TimeFormat }) {
  // Keep an existing off-quarter time (set before this rule) selectable, so
  // opening the form doesn't silently change it.
  const options = value && !QUARTERS.includes(value) ? [...QUARTERS, value].sort() : QUARTERS;
  return (
    <select id={name} name={name} required defaultValue={value} aria-describedby="time_hint">
      <option value="" disabled>
        Pick a time
      </option>
      {options.map((t) => (
        <option key={t} value={t}>
          {formatClock(t, timeFormat)}
        </option>
      ))}
    </select>
  );
}

function LevelInput({ name, label, value }: { name: string; label: string; value: number | null }) {
  return (
    <>
      <label htmlFor={name}>{label}</label>
      <input
        id={name}
        name={name}
        type="number"
        inputMode="numeric"
        min={1}
        max={20}
        step={1}
        defaultValue={value ?? ""}
        aria-describedby="level_hint"
      />
    </>
  );
}

export function SessionForm({
  values,
  tables,
  dms,
  campaignName,
  campaignId = null,
  sessionId = null,
  version = "",
  copied = false,
  titleHint = null,
  canChangeDm = true,
  openDefaultHint = null,
  timeFormat,
  rule,
  campaignRule,
}: {
  values: SessionFormValues;
  tables: TableOption[];
  dms: DmOption[];
  campaignName: string;
  // Exactly one of these: campaignId to create, sessionId to edit.
  campaignId?: string | null;
  sessionId?: string | null;
  // Editing: sessionVersion() of the details shown here.
  version?: string;
  // Creating: filled in from a cancelled or ended session.
  copied?: boolean;
  // Creating from a session with its own name: asks for a new one.
  titleHint?: string | null;
  // A fill-in DM can edit the session but not hand it to someone else.
  canChangeDm?: boolean;
  // What the database fills in when the opening times are left empty.
  openDefaultHint?: string | null;
  // The DM's 12h/24h setting, for the time dropdown labels.
  timeFormat: TimeFormat;
  // This session's own regulars numbers; null hides them (the database
  // doesn't have them yet).
  rule: RegularRule | null;
  // The campaign's, which apply when the session has none.
  campaignRule: RegularRule;
}) {
  const [state, action, pending] = useActionState(sessionId ? updateSession : createSession, null);
  // The answer the DM went back from, so its question stays closed.
  const [dismissed, setDismissed] = useState<FormState>(null);
  // The details this form was opened with. The page can load again underneath
  // it, for example after saving the recap, without filling in the form again.
  const [opened] = useState({ version, status: values.status });
  const asking = state !== dismissed && state?.confirmKey ? state : null;
  const currentDm = dms.find((d) => d.id === values.dm_id);

  return (
    // onSubmit runs the action itself so React doesn't reset the form after
    // each submit: on an error the DM keeps what they typed.
    <form
      action={action}
      className="stack-form"
      // A reload shows what's saved: some browsers put old input back.
      autoComplete="off"
      onSubmit={(e) => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        // Which button was pressed isn't part of the form's own data.
        const button = (e.nativeEvent as SubmitEvent).submitter;
        if (button instanceof HTMLButtonElement && button.name) data.set(button.name, button.value);
        startTransition(() => action(data));
      }}
    >
      {campaignId && <input type="hidden" name="campaign_id" value={campaignId} />}
      {sessionId && (
        <>
          <input type="hidden" name="session_id" value={sessionId} />
          <input type="hidden" name="version" value={state?.version ?? opened.version} />
          <input type="hidden" name="orig_status" value={opened.status} />
          <input type="hidden" name="orig_start_time" value={values.start_time} />
          <input type="hidden" name="orig_end_time" value={values.end_time} />
        </>
      )}

      <label htmlFor="title">Title (optional)</label>
      <p className="muted hint" id="title_hint">
        {titleHint && <>{titleHint} </>}
        Leave empty to use the campaign name, &quot;{campaignName}&quot;.
      </p>
      <input
        id="title"
        name="title"
        maxLength={120}
        autoComplete="off"
        defaultValue={values.title}
        aria-describedby="title_hint"
      />

      <label htmlFor="table_id">Table</label>
      <select id="table_id" name="table_id" required defaultValue={values.table_id}>
        <option value="" disabled>
          Pick a table
        </option>
        {tables.map((t) => (
          <option key={t.id} value={t.id}>
            {t.label}
          </option>
        ))}
      </select>

      <label htmlFor="date">Date</label>
      <input id="date" name="date" type="date" required defaultValue={values.date} />
      <p className="muted hint" id="time_hint">
        Times are the venue&apos;s local time. An end time earlier
        than the start means the session ends after midnight.
      </p>
      <div className="inline-field">
        <div className="field">
          <label htmlFor="start_time">Starts</label>
          <TimeSelect timeFormat={timeFormat} name="start_time" value={values.start_time} />
        </div>
        <div className="field">
          <label htmlFor="end_time">Ends</label>
          <TimeSelect timeFormat={timeFormat} name="end_time" value={values.end_time} />
        </div>
      </div>

      <label htmlFor="seat_cap">Seat cap</label>
      <input
        id="seat_cap"
        name="seat_cap"
        type="number"
        inputMode="numeric"
        required
        min={1}
        max={50}
        step={1}
        defaultValue={values.seat_cap ?? ""}
      />

      <fieldset className="open-default">
        <legend>Character level (optional)</legend>
        <p className="muted hint" id="level_hint">
          Shown to players; not checked at signup.
          {!sessionId && !copied && " Filled in from this campaign's last session that took place (or its starting level)."}
        </p>
        <div className="inline-field">
          <LevelInput name="min_level" label="From" value={values.min_level} />
          <LevelInput name="max_level" label="to" value={values.max_level} />
        </div>
      </fieldset>

      <label htmlFor="description">Description (optional)</label>
      <LimitedTextarea id="description" max={4000} rows={4} defaultValue={values.description} />

      <label htmlFor="dm_id">DM for this session</label>
      {canChangeDm ? (
        <>
          <p className="muted hint" id="dm_hint">
            For a fill-in. Only people with the DM role are listed. The DM named here can
            edit this session and read its signups.
          </p>
          <select id="dm_id" name="dm_id" defaultValue={values.dm_id} aria-describedby="dm_hint">
            <option value="">No one named</option>
            {dms.map((d) => (
              <option key={d.id} value={d.id}>
                {d.display_name}
              </option>
            ))}
          </select>
        </>
      ) : (
        <>
          <input type="hidden" name="dm_id" value={values.dm_id} />
          <p className="muted">
            {currentDm?.display_name ?? "You"} (only the campaign&apos;s DMs can change this)
          </p>
        </>
      )}

      <label htmlFor="status">Status</label>
      <p className="muted hint" id="status_hint">
        Draft: only DMs see it. Published: on the board. Cancelled: stays on the board,
        struck through, with no signups.
      </p>
      <select id="status" name="status" defaultValue={values.status} aria-describedby="status_hint">
        <option value="draft">Draft</option>
        <option value="published">Published</option>
        <option value="cancelled">Cancelled</option>
      </select>

      <fieldset className="open-default">
        <legend>Signups open (optional)</legend>
        <p className="muted hint" id="open_hint">
          {openDefaultHint ??
            "Empty means players can sign up as soon as the session is published."}
        </p>
        <label htmlFor="general_open_at">Everyone</label>
        <input
          key={`general ${values.general_open_at}`} // shows a time the database filled in
          id="general_open_at"
          name="general_open_at"
          type="datetime-local"
          defaultValue={values.general_open_at}
          aria-describedby="open_hint"
        />
        <label htmlFor="priority_open_at">
          {rule ? "Regulars" : "Regulars (not switched on yet)"}
        </label>
        <input
          key={`priority ${values.priority_open_at}`}
          id="priority_open_at"
          name="priority_open_at"
          type="datetime-local"
          defaultValue={values.priority_open_at}
          aria-describedby="open_hint"
        />
      </fieldset>
      {rule && (
        <RegularsFields
          rule={rule}
          hint={`For this session only. Leave both empty for the campaign's rule: ${campaignRule.regular_n ?? DEFAULT_RULE.n} of the last ${campaignRule.regular_m ?? DEFAULT_RULE.m}. ${REGULARS.who}`}
        />
      )}

      {/* Hidden, not removed, while the DM confirms: it remembers what was saved.
          It also stays the form's first submit button, so pressing Enter in a
          field asks again instead of confirming. */}
      {sessionId ? (
        <div hidden={asking !== null}>
          <SaveButton label="Save changes" pending={pending} result={state} />
        </div>
      ) : (
        <button type="submit" className="btn" disabled={pending}>
          {pending ? "Saving…" : "Create session"}
        </button>
      )}
      {asking?.confirmKey && (
        <ConfirmChanges
          moves={asking.moves}
          clashes={asking.clashes}
          confirmKey={asking.confirmKey}
          timeFormat={timeFormat}
          pending={pending}
          onCancel={() => setDismissed(state)}
        />
      )}
      {state !== dismissed && <Result state={state} />}
    </form>
  );
}

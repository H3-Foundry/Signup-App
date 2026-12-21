"use client";

// Forms for the admin venues page. The database decides who may write
// (admins only); these only collect input and show results.
import { startTransition, useActionState, useEffect, useRef } from "react";
import { ConfirmDeleteButton, SaveButton } from "./FormButtons";
import {
  TABLE_NAME_MAX,
  VENUE_ADDRESS_MAX,
  VENUE_NAME_MAX,
  VENUE_TIMEZONES,
} from "@/lib/manage/venues";
import { deleteTable, deleteVenue, saveTable, saveVenue, type FormState } from "./venue-actions";

function Result({ state }: { state: FormState }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
    </p>
  );
}

// Runs the action without React's automatic form reset, so a refused change
// keeps what was typed on screen next to the reason.
function submitWithoutReset(action: (data: FormData) => void) {
  return (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    startTransition(() => action(data));
  };
}

// Clears an "add" form once its add succeeded, ready for the next one.
function useClearOnSuccess(state: FormState, isAdd: boolean) {
  const ref = useRef<HTMLFormElement>(null);
  useEffect(() => {
    if (isAdd && state?.ok) ref.current?.reset();
  }, [state, isAdd]);
  return ref;
}

export function VenueForm({
  venue,
}: {
  venue?: { id: string; name: string; address: string | null; timezone: string; has_sessions: boolean };
}) {
  const [state, action, pending] = useActionState(saveVenue, null);
  const p = venue ? `venue-${venue.id}` : "venue-new";
  const tzOptions =
    venue && !VENUE_TIMEZONES.some((z) => z.value === venue.timezone)
      ? [{ value: venue.timezone, label: venue.timezone }, ...VENUE_TIMEZONES]
      : VENUE_TIMEZONES;
  const ref = useClearOnSuccess(state, !venue);
  return (
    <form ref={ref} action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      {venue && <input type="hidden" name="venue_id" value={venue.id} />}
      <label htmlFor={`${p}-name`}>Venue name</label>
      <input
        id={`${p}-name`}
        name="name"
        defaultValue={venue?.name ?? ""}
        maxLength={VENUE_NAME_MAX}
        required
        autoComplete="off"
      />
      <label htmlFor={`${p}-address`}>Address (optional)</label>
      <input
        id={`${p}-address`}
        name="address"
        defaultValue={venue?.address ?? ""}
        maxLength={VENUE_ADDRESS_MAX}
        autoComplete="off"
      />
      <label htmlFor={`${p}-tz`}>Time zone</label>
      {venue?.has_sessions && (
        <p className="muted hint" id={`${p}-tz-hint`}>
          Locked: this venue already has sessions, and changing it would shift their times.
        </p>
      )}
      <select
        id={`${p}-tz`}
        name="timezone"
        defaultValue={venue?.timezone ?? "America/Chicago"}
        disabled={venue?.has_sessions}
        aria-describedby={venue?.has_sessions ? `${p}-tz-hint` : undefined}
      >
        {tzOptions.map((z) => (
          <option key={z.value} value={z.value}>
            {z.label}
          </option>
        ))}
      </select>
      {/* A disabled select isn't submitted, so send the saved zone instead. */}
      {venue?.has_sessions && <input type="hidden" name="timezone" value={venue.timezone} />}
      <div>
        {venue ? (
          <SaveButton label="Save venue" pending={pending} result={state} />
        ) : (
          <button type="submit" className="btn" disabled={pending}>
            {pending ? "Saving…" : "Add venue"}
          </button>
        )}
      </div>
      <Result state={state} />
    </form>
  );
}

export function DeleteVenueForm({ venueId, name }: { venueId: string; name: string }) {
  const [state, action, pending] = useActionState(deleteVenue, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="venue_id" value={venueId} />
      <ConfirmDeleteButton
        label="Delete venue"
        ariaLabel={`Delete venue ${name}`}
        question={`Delete the venue "${name}"? This can't be undone.`}
        confirmLabel="Yes, delete venue"
        pending={pending}
      />
      <Result state={state} />
    </form>
  );
}

export function TableForm({
  venueId,
  table,
}: {
  venueId: string;
  table?: { id: string; name: string; sort_order: number };
}) {
  const [state, action, pending] = useActionState(saveTable, null);
  const p = table ? `table-${table.id}` : `table-new-${venueId}`;
  const ref = useClearOnSuccess(state, !table);
  return (
    <form ref={ref} action={action} onSubmit={submitWithoutReset(action)} className="stack-form">
      <input type="hidden" name="venue_id" value={venueId} />
      {table && <input type="hidden" name="table_id" value={table.id} />}
      <div className="table-fields">
        <div className="table-name">
          <label htmlFor={`${p}-name`}>{table ? "Table name" : "New table"}</label>
          <input
            id={`${p}-name`}
            name="name"
            defaultValue={table?.name ?? ""}
            placeholder={table ? undefined : "e.g. Table 3"}
            maxLength={TABLE_NAME_MAX}
            required
            autoComplete="off"
          />
        </div>
        <div className="table-sort">
          <label htmlFor={`${p}-sort`}>Order</label>
          <input
            id={`${p}-sort`}
            name="sort_order"
            defaultValue={String(table?.sort_order ?? 0)}
            inputMode="numeric"
            pattern="[0-9]{1,3}"
            maxLength={3}
          />
        </div>
      </div>
      <div>
        {table ? (
          <SaveButton label="Save table" pending={pending} result={state} />
        ) : (
          <button type="submit" className="btn" disabled={pending}>
            {pending ? "Saving…" : "Add table"}
          </button>
        )}
      </div>
      <Result state={state} />
    </form>
  );
}

export function DeleteTableForm({ tableId, name }: { tableId: string; name: string }) {
  const [state, action, pending] = useActionState(deleteTable, null);
  return (
    <form action={action} onSubmit={submitWithoutReset(action)}>
      <input type="hidden" name="table_id" value={tableId} />
      <ConfirmDeleteButton
        label="Delete table"
        ariaLabel={`Delete table ${name}`}
        question={`Delete the table "${name}"? This can't be undone.`}
        confirmLabel="Yes, delete table"
        pending={pending}
      />
      <Result state={state} />
    </form>
  );
}

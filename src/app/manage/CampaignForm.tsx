"use client";

// One form for creating and editing a campaign. A client component only so it
// can show the action's result and a pending state; the work happens in
// ./actions.ts and the database decides who may do it.
import { LimitedTextarea } from "./LimitedTextarea";
import { startTransition, useActionState } from "react";
import { SaveButton } from "./FormButtons";
import { RegularsFields } from "./RegularsFields";
import { DEFAULT_RULE } from "@/lib/manage/regulars";
import { REGULARS } from "@/lib/messages";
import { createCampaign, updateCampaign, type FormState } from "./actions";
import type { CampaignDetail, FormOptions } from "@/lib/manage/data";

function Result({ state }: { state: FormState }) {
  if (!state) return null;
  return (
    <p role={state.ok ? "status" : "alert"} className={state.ok ? "muted" : "error"}>
      {state.message}
    </p>
  );
}

// "10:01:00" -> "10:01" for <input type="time">.
function hhmm(t: string | null): string {
  return t ? t.slice(0, 5) : "";
}

function OpenDefault({
  prefix,
  legend,
  hint,
  days,
  time,
}: {
  prefix: string;
  legend: string;
  hint: string;
  days: number | null;
  time: string | null;
}) {
  return (
    <fieldset className="open-default">
      <legend>{legend}</legend>
      <p className="muted hint" id={`${prefix}_hint`}>
        {hint}
      </p>
      <div className="inline-field">
        <label htmlFor={`${prefix}_days`}>Days before</label>
        <input
          id={`${prefix}_days`}
          name={`${prefix}_days`}
          type="number"
          inputMode="numeric"
          min={0}
          max={30}
          step={1}
          defaultValue={days ?? ""}
          aria-describedby={`${prefix}_hint`}
        />
        <label htmlFor={`${prefix}_time`}>at</label>
        <input
          id={`${prefix}_time`}
          name={`${prefix}_time`}
          type="time"
          defaultValue={hhmm(time)}
          aria-describedby={`${prefix}_hint`}
        />
      </div>
    </fieldset>
  );
}

export function CampaignForm({
  options,
  campaign = null,
}: {
  options: FormOptions;
  // null = create a new campaign.
  campaign?: CampaignDetail | null;
}) {
  const [state, action, pending] = useActionState(
    campaign ? updateCampaign : createCampaign,
    null,
  );
  const activeStatus = options.statuses.find((s) => s.allows_signups);

  return (
    // onSubmit runs the action itself so React doesn't reset the form after
    // each submit: on a validation error the DM keeps what they typed.
    // action= stays as the no-JavaScript fallback.
    <form
      action={action}
      className="stack-form"
      onSubmit={(e) => {
        e.preventDefault();
        const data = new FormData(e.currentTarget);
        startTransition(() => action(data));
      }}
    >
      {campaign && <input type="hidden" name="campaign_id" value={campaign.id} />}

      <label htmlFor="name">Campaign name</label>
      <input
        id="name"
        name="name"
        required
        maxLength={80}
        autoComplete="off"
        defaultValue={campaign?.name ?? ""}
      />

      <label htmlFor="type_id">Type</label>
      <select id="type_id" name="type_id" required defaultValue={campaign?.type_id ?? ""}>
        <option value="" disabled>
          Pick a type
        </option>
        {options.types.map((t) => (
          <option key={t.id} value={t.id}>
            {t.label}
          </option>
        ))}
      </select>

      <label htmlFor="status_id">Status</label>
      <p className="muted hint" id="status_hint">
        {options.statuses
          .map((s) => `${s.label}: ${s.allows_signups ? "players can sign up" : "no signups"}`)
          .join(" · ")}
      </p>
      <select
        id="status_id"
        name="status_id"
        required
        defaultValue={campaign?.status_id ?? activeStatus?.id ?? ""}
        aria-describedby="status_hint"
      >
        {options.statuses.map((s) => (
          <option key={s.id} value={s.id}>
            {s.label}
          </option>
        ))}
      </select>

      <label htmlFor="usual_table_id">Usual table (optional)</label>
      <select
        id="usual_table_id"
        name="usual_table_id"
        defaultValue={campaign?.usual_table_id ?? ""}
      >
        <option value="">No usual table</option>
        {options.tables.map((t) => (
          <option key={t.id} value={t.id}>
            {t.label}
          </option>
        ))}
      </select>

      <fieldset className="open-default">
        <legend>Starting character level (optional)</legend>
        <p className="muted hint" id="level_hint">
          Shown to players. A new session starts with the level of this campaign&apos;s
          previous session, or this one if there is none. For a single level, fill in just
          the first box or the same number in both.
        </p>
        <div className="inline-field">
          <label htmlFor="start_min_level">From</label>
          <input
            id="start_min_level"
            name="start_min_level"
            type="number"
            inputMode="numeric"
            min={1}
            max={20}
            step={1}
            defaultValue={campaign?.start_min_level ?? ""}
            aria-describedby="level_hint"
          />
          <label htmlFor="start_max_level">to</label>
          <input
            id="start_max_level"
            name="start_max_level"
            type="number"
            inputMode="numeric"
            min={1}
            max={20}
            step={1}
            defaultValue={campaign?.start_max_level ?? ""}
            aria-describedby="level_hint"
          />
        </div>
      </fieldset>

      <label htmlFor="description">Description (optional)</label>
      <LimitedTextarea
        id="description"
        max={4000}
        rows={6}
        defaultValue={campaign?.description ?? ""}
        hint="Public, on the campaign page. For example: house rules, banned classes or weapons, Adventurers League rules. Line breaks are kept."
      />

      <OpenDefault
        prefix="general"
        legend="Signups open (default for new sessions)"
        hint="Counted from the session's date at the venue. Example: 0 days before at 10:01 opens signups at 10:01 on game day. Leave both empty to open signups as soon as a session is published."
        days={campaign?.general_open_days_before ?? null}
        time={campaign?.general_open_time ?? null}
      />
      <OpenDefault
        prefix="priority"
        legend="Priority signups open (optional)"
        hint="When regulars can sign up. Works only with a time above, and must be no later than it. Leave both empty for no early signup."
        days={campaign?.priority_open_days_before ?? null}
        time={campaign?.priority_open_time ?? null}
      />
      <p className="muted hint">
        Changing these defaults doesn&apos;t change sessions that already exist.
      </p>
      {options.regulars && (
        <RegularsFields
          rule={{ regular_n: campaign?.regular_n ?? null, regular_m: campaign?.regular_m ?? null }}
          hint={`Leave both empty for ${DEFAULT_RULE.n} of the last ${DEFAULT_RULE.m}. Only sessions whose attendance you've entered count. ${REGULARS.who}`}
        />
      )}

      {campaign ? (
        <div>
          <SaveButton label="Save changes" pending={pending} result={state} />
        </div>
      ) : (
        <button type="submit" className="btn" disabled={pending}>
          {pending ? "Saving…" : "Create campaign"}
        </button>
      )}
      <Result state={state} />
    </form>
  );
}

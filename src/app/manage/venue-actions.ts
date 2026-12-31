"use server";

// Admin-only changes to venues and their tables. The database enforces who
// may write (RLS: admins only); these actions check the input and turn
// database errors into sentences.
import { refresh } from "next/cache";
import { isUuid, textField } from "@/lib/form-data";
import { VENUES } from "@/lib/messages";
import {
  TABLE_NAME_MAX,
  VENUE_ADDRESS_MAX,
  VENUE_NAME_MAX,
  VENUE_TIMEZONES,
} from "@/lib/manage/venues";
import { signedInClient } from "@/lib/supabase/server";

export type FormState = { ok: boolean; message: string } | null;


// Postgres error codes: 23505 unique violation, 23503 foreign key violation.
function dbError(
  error: { code?: string; message: string },
  taken: string,
  inUse: string,
  fallback: string,
): string {
  if (error.code === "23505") return taken;
  if (error.code === "23503") return inUse;
  if (error.code === "42501") return VENUES.notAdmin;
  return `${fallback}: ${error.message}`;
}

function checkName(name: string, max: number): string | null {
  if (!name) return VENUES.nameRequired;
  if (name.length > max) return VENUES.nameTooLong(max);
  return null;
}

function isKnownTimezone(tz: string): boolean {
  if (VENUE_TIMEZONES.some((z) => z.value === tz)) return true;
  // A zone saved earlier outside the list is accepted if it's a real zone.
  try {
    return Intl.supportedValuesOf("timeZone").includes(tz);
  } catch {
    return false;
  }
}

// RLS turns a refused change into "0 rows", and so does a row that's gone.
// Anyone can read venues and tables, so looking it up tells which it was.
async function isGone(
  supabase: Awaited<ReturnType<typeof signedInClient>>["supabase"],
  table: "venues" | "game_tables",
  id: string,
): Promise<boolean> {
  const { data, error } = await supabase.from(table).select("id").eq("id", id).maybeSingle();
  return !error && !data;
}

function parseSort(raw: string): number | null {
  if (raw === "") return 0;
  if (!/^\d{1,3}$/.test(raw)) return null;
  return Number(raw);
}

export async function saveVenue(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: VENUES.notAdmin };

  const id = textField(formData, "venue_id");
  const name = textField(formData, "name");
  const address = textField(formData, "address");
  const timezone = textField(formData, "timezone");
  if (id && !isUuid(id)) return { ok: false, message: VENUES.missingVenue };
  const nameErr = checkName(name, VENUE_NAME_MAX);
  if (nameErr) return { ok: false, message: nameErr };
  if (address.length > VENUE_ADDRESS_MAX) {
    return { ok: false, message: VENUES.addressTooLong(VENUE_ADDRESS_MAX) };
  }
  if (!isKnownTimezone(timezone)) return { ok: false, message: VENUES.pickTimezone };

  const row = { name, address: address || null, timezone };

  if (!id) {
    const { error } = await supabase.from("venues").insert(row);
    if (error) {
      return { ok: false, message: dbError(error, VENUES.venueNameTaken, VENUES.saveFailed, VENUES.saveFailed) };
    }
    refresh();
    return { ok: true, message: VENUES.venueAdded };
  }

  // Changing the time zone would shift the local times of existing sessions,
  // so it's refused once the venue has any.
  const { data: current, error: curErr } = await supabase
    .from("venues")
    .select("timezone")
    .eq("id", id)
    .maybeSingle<{ timezone: string }>();
  if (curErr) return { ok: false, message: `${VENUES.saveFailed}: ${curErr.message}` };
  if (!current) {
    refresh();
    return { ok: false, message: VENUES.goneMeanwhile };
  }
  if (current.timezone !== timezone) {
    const { count, error: cErr } = await supabase
      .from("sessions")
      .select("id", { count: "exact", head: true })
      .eq("venue_id", id);
    if (cErr) return { ok: false, message: `${VENUES.saveFailed}: ${cErr.message}` };
    if ((count ?? 0) > 0) return { ok: false, message: VENUES.timezoneLocked };
  }

  // RLS hides a refused update as "0 rows", so ask for the row back.
  const { data, error } = await supabase.from("venues").update(row).eq("id", id).select("id");
  if (error) {
    return { ok: false, message: dbError(error, VENUES.venueNameTaken, VENUES.saveFailed, VENUES.saveFailed) };
  }
  if (!data || data.length === 0) {
    if (!(await isGone(supabase, "venues", id))) return { ok: false, message: VENUES.notAdmin };
    refresh();
    return { ok: false, message: VENUES.goneMeanwhile };
  }
  refresh();
  return { ok: true, message: VENUES.saved };
}

export async function deleteVenue(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: VENUES.notAdmin };
  const id = textField(formData, "venue_id");
  if (!isUuid(id)) return { ok: false, message: VENUES.missingVenue };

  const { data, error } = await supabase.from("venues").delete().eq("id", id).select("id");
  if (error) {
    return { ok: false, message: dbError(error, VENUES.venueNameTaken, VENUES.venueInUse, VENUES.deleteFailed) };
  }
  if (!data || data.length === 0) {
    if (!(await isGone(supabase, "venues", id))) return { ok: false, message: VENUES.notAdmin };
    refresh();
    return { ok: true, message: VENUES.alreadyDeleted };
  }
  refresh();
  return { ok: true, message: VENUES.deleted };
}

export async function saveTable(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: VENUES.notAdmin };

  const id = textField(formData, "table_id");
  const venueId = textField(formData, "venue_id");
  const name = textField(formData, "name");
  const sort = parseSort(textField(formData, "sort_order"));
  if (id && !isUuid(id)) return { ok: false, message: VENUES.missingTable };
  if (!id && !isUuid(venueId)) return { ok: false, message: VENUES.missingVenue };
  const nameErr = checkName(name, TABLE_NAME_MAX);
  if (nameErr) return { ok: false, message: nameErr };
  if (sort === null) return { ok: false, message: VENUES.sortOrder };

  if (!id) {
    const { error } = await supabase
      .from("game_tables")
      .insert({ venue_id: venueId, name, sort_order: sort });
    if (error) {
      return { ok: false, message: dbError(error, VENUES.tableNameTaken, VENUES.missingVenue, VENUES.saveFailed) };
    }
    refresh();
    return { ok: true, message: VENUES.tableAdded };
  }

  // A table never moves to another venue (sessions point at the pair).
  const { data, error } = await supabase
    .from("game_tables")
    .update({ name, sort_order: sort })
    .eq("id", id)
    .select("id");
  if (error) {
    return { ok: false, message: dbError(error, VENUES.tableNameTaken, VENUES.saveFailed, VENUES.saveFailed) };
  }
  if (!data || data.length === 0) {
    if (!(await isGone(supabase, "game_tables", id))) return { ok: false, message: VENUES.notAdmin };
    refresh();
    return { ok: false, message: VENUES.goneMeanwhile };
  }
  refresh();
  return { ok: true, message: VENUES.saved };
}

export async function deleteTable(_prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, userId } = await signedInClient();
  if (!userId) return { ok: false, message: VENUES.notAdmin };
  const id = textField(formData, "table_id");
  if (!isUuid(id)) return { ok: false, message: VENUES.missingTable };

  const { data, error } = await supabase.from("game_tables").delete().eq("id", id).select("id");
  if (error) {
    return { ok: false, message: dbError(error, VENUES.tableNameTaken, VENUES.tableInUse, VENUES.deleteFailed) };
  }
  if (!data || data.length === 0) {
    if (!(await isGone(supabase, "game_tables", id))) return { ok: false, message: VENUES.notAdmin };
    refresh();
    return { ok: true, message: VENUES.alreadyDeleted };
  }
  refresh();
  return { ok: true, message: VENUES.deleted };
}

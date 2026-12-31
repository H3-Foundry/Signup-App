// Reading submitted forms, shared by the server actions.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

// A text field, trimmed; "" when it's missing. Browsers send each line break as
// two characters but count it as one, so without this a long text could pass
// the box's limit and be refused here.
export function textField(formData: FormData, key: string): string {
  const v = formData.get(key);
  return typeof v === "string" ? v.replace(/\r\n?/g, "\n").trim() : "";
}

// An optional level, 1 to 20: null when empty, undefined when it isn't valid.
export function levelField(formData: FormData, key: string): number | null | undefined {
  const raw = textField(formData, key);
  if (raw === "") return null;
  if (!/^\d{1,2}$/.test(raw)) return undefined;
  const n = Number(raw);
  return n >= 1 && n <= 20 ? n : undefined;
}

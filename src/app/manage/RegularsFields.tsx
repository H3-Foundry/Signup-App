// "Came to N of the last M sessions", on the campaign and session forms.
import { RULE_MAX, type RegularRule } from "@/lib/manage/regulars";

export function RegularsFields({ rule, hint }: { rule: RegularRule; hint: string }) {
  const box = (name: "regular_n" | "regular_m", label: string) => (
    <>
      <label htmlFor={name}>{label}</label>
      <input
        id={name}
        name={name}
        type="number"
        inputMode="numeric"
        min={1}
        max={RULE_MAX}
        step={1}
        defaultValue={rule[name] ?? ""}
        aria-describedby="regulars_hint"
      />
    </>
  );
  return (
    <fieldset className="open-default">
      <legend>Who is a regular (optional)</legend>
      <p className="muted hint" id="regulars_hint">
        {hint}
      </p>
      <div className="inline-field">
        {box("regular_n", "Came to")}
        {box("regular_m", "of the last")}
        <span>sessions</span>
      </div>
    </fieldset>
  );
}

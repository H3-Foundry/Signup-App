"use client";

// Name, species and classes in one form, saved together by save_character().
// The fields are controlled so the total level and the Save button follow
// along, and a refused form keeps what was typed.
import { startTransition, useId, useRef, useState, type FormEvent } from "react";
import { PROFILE } from "@/lib/messages";
import { CLASS_NAME_MAX, CLASS_SUGGESTIONS, SUBCLASS_MAX, TOTAL_LEVEL_MAX } from "@/lib/profile/classes";
import type { Character } from "@/lib/profile/data";

type Row = { key: number; class_name: string; class_level: string; subclass: string };

const summary = (name: string, species: string, rows: Omit<Row, "key">[]) =>
  JSON.stringify([
    name.trim(),
    species.trim(),
    rows.map((r) => [r.class_name.trim(), r.class_level.trim(), r.subclass.trim()]),
  ]);

export function EditCharacterForm({
  character,
  action,
  pending,
  onSubmitted,
}: {
  character: Character;
  action: (data: FormData) => void;
  pending: boolean;
  onSubmitted: () => void;
}) {
  const id = useId();
  const saved = character.classes.map((c) => ({
    class_name: c.class_name,
    class_level: String(c.class_level),
    subclass: c.subclass ?? "",
  }));
  const [name, setName] = useState(character.name);
  const [species, setSpecies] = useState(character.species ?? "");
  const [rows, setRows] = useState<Row[]>(saved.map((r, key) => ({ key, ...r })));
  const nextKey = useRef(saved.length);

  const total = rows.reduce((sum, r) => sum + (Number(r.class_level) || 0), 0);
  const tooHigh = total > TOTAL_LEVEL_MAX;
  const changed = summary(name, species, rows) !== summary(character.name, character.species ?? "", saved);

  const change = (key: number, field: Partial<Row>) =>
    setRows((all) => all.map((r) => (r.key === key ? { ...r, ...field } : r)));
  const add = () => {
    const key = nextKey.current++;
    setRows((all) => [...all, { key, class_name: "", class_level: "1", subclass: "" }]);
  };

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault(); // no automatic reset
    const data = new FormData(e.currentTarget);
    onSubmitted();
    startTransition(() => action(data));
  }

  return (
    <form action={action} onSubmit={submit} className="stack-form">
      <input type="hidden" name="character_id" value={character.id} />
      <label htmlFor={`${id}name`}>Name</label>
      <input
        id={`${id}name`}
        name="name"
        value={name}
        onChange={(e) => setName(e.target.value)}
        required
        maxLength={64}
        autoComplete="off"
      />
      <label htmlFor={`${id}species`}>Species (optional)</label>
      <input
        id={`${id}species`}
        name="species"
        value={species}
        onChange={(e) => setSpecies(e.target.value)}
        maxLength={64}
        autoComplete="off"
      />
      <datalist id={`${id}classes`}>
        {CLASS_SUGGESTIONS.map((c) => (
          <option key={c} value={c} />
        ))}
      </datalist>
      {rows.map((r, i) => (
        <fieldset key={r.key} className="class-row">
          <legend>{rows.length === 1 ? "Class" : `Class ${i + 1}`}</legend>
          <div className="class-main">
            <div>
              <label htmlFor={`${id}class${r.key}`}>Class name</label>
              <input
                id={`${id}class${r.key}`}
                name="class_name"
                list={`${id}classes`}
                value={r.class_name}
                onChange={(e) => change(r.key, { class_name: e.target.value })}
                required
                maxLength={CLASS_NAME_MAX}
                autoComplete="off"
              />
            </div>
            <div className="class-level">
              <label htmlFor={`${id}level${r.key}`}>Level</label>
              <input
                id={`${id}level${r.key}`}
                name="class_level"
                type="number"
                inputMode="numeric"
                min={1}
                max={TOTAL_LEVEL_MAX}
                value={r.class_level}
                onChange={(e) => change(r.key, { class_level: e.target.value })}
                required
              />
            </div>
          </div>
          <label htmlFor={`${id}subclass${r.key}`}>Subclass (optional)</label>
          <input
            id={`${id}subclass${r.key}`}
            name="subclass"
            value={r.subclass}
            onChange={(e) => change(r.key, { subclass: e.target.value })}
            maxLength={SUBCLASS_MAX}
            autoComplete="off"
          />
          <button
            type="button"
            className="btn btn-secondary"
            onClick={() => setRows((all) => all.filter((x) => x.key !== r.key))}
          >
            Remove class
          </button>
        </fieldset>
      ))}
      {rows.length < TOTAL_LEVEL_MAX && (
        <button type="button" className="btn btn-secondary" onClick={add}>
          {rows.length === 0 ? "Add a class" : "Add another class"}
        </button>
      )}
      {rows.length > 0 && (
        <p className={tooHigh ? "error" : "muted"} role={tooHigh ? "alert" : undefined}>
          Total level: {total}
          {tooHigh && `. ${PROFILE.totalTooHigh(TOTAL_LEVEL_MAX)}`}
        </p>
      )}
      <button type="submit" className="btn" disabled={pending || !changed || tooHigh}>
        {pending ? "Saving…" : "Save"}
      </button>
    </form>
  );
}

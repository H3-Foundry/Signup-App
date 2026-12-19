"use client";

// A textarea with its character limit shown above it and a running count
// below it. The browser stops typing at the limit; the server and the
// database check it again.
import { useState } from "react";

export function LimitedTextarea({
  id,
  max,
  defaultValue,
  rows,
  hint,
}: {
  id: string;
  max: number;
  defaultValue: string;
  rows: number;
  hint?: React.ReactNode;
}) {
  const [length, setLength] = useState(defaultValue.length);
  return (
    <>
      <p className="muted hint" id={`${id}_hint`}>
        {hint}
        {hint ? " " : ""}
        <strong>Up to {max.toLocaleString("en-US")} characters.</strong>
      </p>
      <textarea
        id={id}
        name={id}
        rows={rows}
        maxLength={max}
        defaultValue={defaultValue}
        aria-describedby={`${id}_hint ${id}_count`}
        onChange={(e) => setLength(e.currentTarget.value.length)}
      />
      <p className="muted hint char-count" id={`${id}_count`}>
        {length.toLocaleString("en-US")} / {max.toLocaleString("en-US")}
      </p>
    </>
  );
}

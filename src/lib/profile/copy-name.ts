// The name suggested for a copy: "Copy 1 of Mira", then "Copy 2 of Mira".
// Copying a copy counts on from the original's copies.
const COPY = /^Copy (\d+) of (.+)$/i;

export function nextCopyName(name: string, existing: string[], max = 64): string {
  const base = COPY.exec(name)?.[2] ?? name;
  let highest = 0;
  for (const other of existing) {
    const copy = COPY.exec(other);
    if (copy && copy[2].toLowerCase() === base.toLowerCase()) {
      highest = Math.max(highest, Number(copy[1]));
    }
  }
  return `Copy ${highest + 1} of ${base}`.slice(0, max).trim();
}

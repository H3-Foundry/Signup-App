// Reads one test file's output on stdin; prints a line and exits 1 if any case
// failed or there are no results.
import { readFileSync } from "node:fs";

const file = process.argv[2];
const output = readFileSync(0, "utf8");
const found = /TEST_RESULTS (\[[\s\S]*\])/.exec(output);
const cases = found ? JSON.parse(found[1]) : [];
const bad = cases.filter((c) => c.ok !== true);
if (cases.length === 0) {
  console.log(`FAIL ${file}: no results\n${output.slice(0, 2000)}`);
} else {
  console.log(`${bad.length ? "FAIL" : "ok  "} ${file}: ${cases.length - bad.length} of ${cases.length}`);
  for (const c of bad) console.log("     ", JSON.stringify(c));
}
process.exit(cases.length === 0 || bad.length ? 1 : 0);

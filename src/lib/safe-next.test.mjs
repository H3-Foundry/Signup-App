// Run with: node --test src/lib/safe-next.test.mjs
import assert from "node:assert/strict";
import test from "node:test";
import { safeNextPath } from "./safe-next.ts";

test("keeps paths on this site", () => {
  for (const path of [
    "/",
    "/#s-00000000-0000-4000-8000-000000000001",
    "/sessions/00000000-0000-4000-8000-000000000001",
    "/profile?campaign=1&from=2",
    "/manage/campaigns/1?x=%2Fy#z",
  ]) {
    assert.equal(safeNextPath(path), path);
  }
});

test("anything else goes to the profile page", () => {
  for (const next of [null, undefined, "", "profile", "https://example.com/", "//example.com", "javascript:void(0)"]) {
    assert.equal(safeNextPath(next), "/profile");
  }
});

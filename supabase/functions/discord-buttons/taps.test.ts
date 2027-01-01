// Run: node --test supabase/functions/discord-buttons/taps.test.ts
// Signs requests with its own key, like Discord does; nothing is sent.
import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import { test } from "node:test";
import { type Answer, type Deps, answeredBy, handle } from "./taps.ts";

const { publicKey, privateKey } = generateKeyPairSync("ed25519");
const hexKey = publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("hex");
const ID = "00000001-1111-4222-8333-444444444444";
const ANSWER: Answer = { content: "You have a seat", components: [] };

function signed(body: unknown, tamper = false): Request {
  const text = JSON.stringify(body);
  const signature = sign(null, Buffer.from("1700000000" + text), privateKey).toString("hex");
  return new Request("https://x.invalid/", {
    method: "POST",
    headers: { "X-Signature-Ed25519": signature, "X-Signature-Timestamp": "1700000000" },
    body: tamper ? text + " " : text,
  });
}
const tap = (custom_id: string, who: object = { user: { id: "901" } }) =>
  ({ type: 3, application_id: "42", token: "TOK", data: { custom_id }, ...who });

function setup(answer: Deps["answer"] = async () => ANSWER, patienceMs = 1000) {
  const asked: string[][] = [];
  const sent: { url: string; method: string; body: Record<string, unknown> }[] = [];
  const jobs: Promise<unknown>[] = [];
  const deps: Deps = {
    publicKey: hexKey,
    patienceMs,
    answer: (...args) => (asked.push(args.filter((x) => x !== undefined)), answer(...args)),
    later: (work) => void jobs.push(work),
    fetch: (async (url: string, init: RequestInit) => {
      sent.push({ url, method: init.method as string, body: JSON.parse(init.body as string) });
      return new Response("{}");
    }) as unknown as typeof fetch,
  };
  return { deps, asked, sent, jobs };
}

test("Discord's test call gets its answer", async () => {
  const { deps } = setup();
  const res = await handle(signed({ type: 1 }), deps);
  assert.equal(res.status, 200);
  assert.match(res.headers.get("content-type") ?? "", /application\/json/);
  assert.deepEqual(await res.json(), { type: 1 });
});

test("a wrong, broken or missing signature is refused, and nothing happens", async () => {
  const { deps, asked } = setup();
  assert.equal((await handle(signed(tap(`take:${ID}`), true), deps)).status, 401);
  for (const headers of [{}, { "X-Signature-Ed25519": "zz", "X-Signature-Timestamp": "1" }, { "X-Signature-Ed25519": "0".repeat(128), "X-Signature-Timestamp": "1" }]) {
    const req = new Request("https://x.invalid/", { method: "POST", headers: headers as Record<string, string>, body: '{"type":1}' });
    assert.equal((await handle(req, deps)).status, 401);
  }
  assert.equal((await handle(new Request("https://x.invalid/"), deps)).status, 405);
  assert.equal(asked.length, 0);
});

test("a tap: asks the database and changes the message, without a ping", async () => {
  const { deps, asked, jobs } = setup();
  const res = await handle(signed(tap(`take:${ID}`)), deps);
  assert.deepEqual(await res.json(), { type: 7, data: { ...ANSWER, allowed_mentions: { parse: [] } } });
  assert.deepEqual(asked, [[ID, "901", "take"]]);
  assert.equal(jobs.length, 0);
});

test("a message in the newer format stays in it, answered at once or late", async () => {
  const message = { message: { flags: (1 << 15) | 4 } };
  const buttons = [{ type: 1, components: [] }];
  const data = { flags: 1 << 15, components: [{ type: 10, content: "Switch?" }, ...buttons], allowed_mentions: { parse: [] } };
  const answer = { content: "Switch?", components: buttons };
  const quick = setup(async () => answer);
  assert.deepEqual(await (await handle(signed({ ...tap(`take:${ID}`), ...message }), quick.deps)).json(), { type: 7, data });
  const slow = setup(() => new Promise((r) => setTimeout(() => r(answer), 40)), 5);
  await handle(signed({ ...tap(`take:${ID}`), ...message }), slow.deps);
  await Promise.all(slow.jobs);
  assert.deepEqual(slow.sent[0].body, data);
});

test("who tapped is also read from a server's message", async () => {
  const { deps, asked } = setup();
  await handle(signed(tap(`leave:${ID}`, { member: { user: { id: "902" } } })), deps);
  assert.deepEqual(asked, [[ID, "902", "leave"]]);
});

test("the buttons that sign up also say with which character", async () => {
  const { deps, asked } = setup();
  const character = ID.replace("0000", "abcd");
  for (const action of ["signup", "wait", "swap", "stay"]) {
    assert.equal((await handle(signed(tap(`${action}:${ID}:${character}`)), deps)).status, 200);
  }
  assert.deepEqual(asked, ["signup", "wait", "swap", "stay"].map((action) => [ID, "901", action, character]));
});

test("each button is answered by its own database function", async () => {
  const { deps, asked } = setup();
  for (const action of ["cant", "giveup", "keepseat"]) {
    assert.equal((await handle(signed(tap(`${action}:${ID}`)), deps)).status, 200);
    assert.equal(answeredBy(action), "answer_reminder_message");
  }
  assert.deepEqual(asked.map((a) => a[2]), ["cant", "giveup", "keepseat"]);
  for (const action of ["take", "no", "leave", "switch", "keep"]) assert.equal(answeredBy(action), "answer_waitlist_message");
  assert.equal(answeredBy("signup", ID), "answer_signup_message");
});

test("unknown buttons are refused", async () => {
  const { deps, asked } = setup();
  for (const id of ["take:nope", `drop:${ID}`, `take:${ID}x`, `take:${ID}:${ID}`, `signup:${ID}`, `signup:${ID}:nope`, ""]) {
    assert.equal((await handle(signed(tap(id)), deps)).status, 400);
  }
  assert.equal(asked.length, 0);
});

test("a slow database: answers in time, then changes the message", async () => {
  const { deps, sent, jobs } = setup(() => new Promise((r) => setTimeout(() => r(ANSWER), 40)), 5);
  const res = await handle(signed(tap(`no:${ID}`)), deps);
  assert.deepEqual(await res.json(), { type: 6 });
  await Promise.all(jobs);
  assert.equal(sent[0].method, "PATCH");
  assert.match(sent[0].url, /\/webhooks\/42\/TOK\/messages\/@original$/);
  assert.equal(sent[0].body.content, "You have a seat");
});

test("a failing database: the player is told, and the message stays as it is", async () => {
  const quick = setup(async () => { throw new Error("down"); });
  const res = await handle(signed(tap(`take:${ID}`)), quick.deps);
  const body = await res.json() as { type: number; data: { flags: number } };
  assert.equal(body.type, 4);
  assert.equal(body.data.flags, 64);

  const slow = setup(() => new Promise((_, no) => setTimeout(() => no(new Error("down")), 40)), 5);
  await handle(signed(tap(`take:${ID}`)), slow.deps);
  await Promise.all(slow.jobs);
  assert.equal(slow.sent[0].method, "POST");
  assert.match(slow.sent[0].url, /\/webhooks\/42\/TOK$/);
});

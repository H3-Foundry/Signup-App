// Run: node --test supabase/functions/send-discord-messages/sender.test.ts
// Uses a fake Discord; nothing is sent.
import assert from "node:assert/strict";
import { test } from "node:test";
import { type ChannelPost, type Outcome, type QueuedMessage, removeButtons, runBatch, sendOne, sendPost } from "./sender.ts";

const msg = (n: number): QueuedMessage => ({
  id: `0000000${n}-1111-4222-8333-444444444444`,
  discord_id: `90${n}`,
  body: `hello ${n}`,
  attempt: 1,
});

type Call = { url: string; method: string; body: Record<string, unknown>; headers: Record<string, string> };
function fakeDiscord(replies: (Response | Error)[]) {
  const calls: Call[] = [];
  const fetchFn = (async (url: string, init: RequestInit) => {
    calls.push({ url, method: init.method as string, body: JSON.parse(init.body as string), headers: init.headers as Record<string, string> });
    const reply = replies.shift();
    if (!reply) throw new Error("unexpected call");
    if (reply instanceof Error) throw reply;
    return reply;
  }) as unknown as typeof fetch;
  return { calls, fetch: fetchFn, botToken: "TOKEN" };
}
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

test("opens the conversation, then sends, with pings off", async () => {
  const d = fakeDiscord([json(200, { id: "chan" }), json(200, { id: "m" })]);
  assert.deepEqual(await sendOne(msg(1), d), { outcome: "sent" });
  assert.match(d.calls[0].url, /\/users\/@me\/channels$/);
  assert.deepEqual(d.calls[0].body, { recipient_id: "901" });
  assert.match(d.calls[1].url, /\/channels\/chan\/messages$/);
  assert.equal(d.calls[1].body.content, "hello 1");
  assert.deepEqual(d.calls[1].body.allowed_mentions, { parse: [] });
  assert.equal(d.calls[1].body.enforce_nonce, true);
  assert.ok((d.calls[1].body.nonce as string).length <= 25);
  assert.equal(d.calls[1].headers.Authorization, "Bot TOKEN");
});

for (const code of [10013, 50007, 50278]) {
  test(`unreachable player (${code}) fails without retrying`, async () => {
    const d = fakeDiscord([json(200, { id: "chan" }), json(403, { code })]);
    assert.deepEqual(await sendOne(msg(1), d), { outcome: "failed", error: `discord_${code}` });
  });
}

test("rate limit: waits as long as Discord says, rounded up", async () => {
  const d = fakeDiscord([json(429, { retry_after: 64.2 })]);
  assert.deepEqual(await sendOne(msg(1), d), {
    outcome: "retry", error: "discord_rate_limit", retryAfterSeconds: 65, stop: true,
  });
});

test("Discord outage and network errors are retried", async () => {
  const down = fakeDiscord([new Response("oops", { status: 502 })]);
  assert.deepEqual(await sendOne(msg(1), down), { outcome: "retry", error: "discord_http_502", stop: false });
  const offline = fakeDiscord([new Error("no network")]);
  assert.deepEqual(await sendOne(msg(1), offline), { outcome: "retry", error: "discord_network", stop: false });
});

test("a batch goes on after one unreachable player", async () => {
  const d = fakeDiscord([json(403, { code: 50007 }), json(200, { id: "c" }), json(200, {})]);
  const results: Outcome[] = [];
  await runBatch({ ...d, claim: async () => [msg(1), msg(2)], finish: async (_m, r) => void results.push(r) });
  assert.deepEqual(results.map((r) => r.outcome), ["failed", "sent"]);
});

test("a bad token stops the batch after one call, and every message is retried later", async () => {
  const d = fakeDiscord([json(401, { code: 0 })]);
  const results: Outcome[] = [];
  await runBatch({ ...d, claim: async () => [msg(1), msg(2), msg(3)], finish: async (_m, r) => void results.push(r) });
  assert.equal(d.calls.length, 1);
  assert.deepEqual(results.map((r) => r.outcome), ["retry", "retry", "retry"]);
});

const post = (messageId: string | null): ChannelPost => ({
  id: "00000009-1111-4222-8333-444444444444", channel_id: "77", discord_message_id: messageId,
  body: "Signup is open @everyone", attempt: 1,
});

test("a new channel post: one call, no ping, and it returns the post's id", async () => {
  const d = fakeDiscord([json(200, { id: "555" })]);
  assert.deepEqual(await sendPost(post(null), d), { outcome: "sent", messageId: "555" });
  assert.equal(d.calls[0].method, "POST");
  assert.match(d.calls[0].url, /\/channels\/77\/messages$/);
  assert.deepEqual(d.calls[0].body.allowed_mentions, { parse: [] });
  assert.equal(d.calls[0].body.enforce_nonce, true);
});

test("a changed post is edited in place, still without a ping", async () => {
  const d = fakeDiscord([json(200, { id: "555" })]);
  assert.deepEqual(await sendPost(post("555"), d), { outcome: "sent", messageId: "555" });
  assert.equal(d.calls[0].method, "PATCH");
  assert.match(d.calls[0].url, /\/channels\/77\/messages\/555$/);
  assert.deepEqual(d.calls[0].body, { content: "Signup is open @everyone", allowed_mentions: { parse: [] } });
});

test("missing permission is tried again; a deleted post is not", async () => {
  const denied = fakeDiscord([json(403, { code: 50013 })]);
  assert.deepEqual(await sendPost(post(null), denied), { outcome: "retry", error: "discord_50013", stop: false });
  const gone = fakeDiscord([json(404, { code: 10008 })]);
  assert.deepEqual(await sendPost(post("555"), gone), { outcome: "failed", error: "discord_10008" });
});

test("a message with buttons: sends them, and returns where the message is", async () => {
  const d = fakeDiscord([json(200, { id: "chan" }), json(200, { id: "m" })]);
  const components = [{ type: 1, components: [] }];
  assert.deepEqual(await sendOne({ ...msg(1), components }, d), { outcome: "sent", messageId: "m", channelId: "chan" });
  const { content, flags } = d.calls[1].body;
  assert.deepEqual([content, flags], [undefined, 1 << 15]);
  assert.deepEqual(d.calls[1].body.components, [{ type: 10, content: "hello 1" }, ...components]);
  assert.deepEqual(d.calls[1].body.allowed_mentions, { parse: [] });
});

test("a message without buttons doesn't mention them", async () => {
  const d = fakeDiscord([json(200, { id: "chan" }), json(200, { id: "m" })]);
  assert.deepEqual(await sendOne({ ...msg(1), components: null }, d), { outcome: "sent" });
  assert.ok(!("components" in d.calls[1].body));
  assert.deepEqual([d.calls[1].body.content, d.calls[1].body.flags], ["hello 1", 1 << 2]);
});

test("removing buttons edits the message in place, without a ping", async () => {
  const item = { id: "x", channel_id: "77", discord_message_id: "555", body: "You have a seat", attempt: 1 };
  const d = fakeDiscord([json(200, { id: "555" })]);
  assert.deepEqual(await removeButtons(item, d), { outcome: "sent" });
  assert.equal(d.calls[0].method, "PATCH");
  assert.match(d.calls[0].url, /\/channels\/77\/messages\/555$/);
  assert.deepEqual(d.calls[0].body, {
    flags: 1 << 15, content: null, embeds: [], components: [{ type: 10, content: "You have a seat" }], allowed_mentions: { parse: [] },
  });
  const gone = fakeDiscord([json(404, { code: 10008 })]);
  assert.deepEqual(await removeButtons(item, gone), { outcome: "failed", error: "discord_10008" });
});

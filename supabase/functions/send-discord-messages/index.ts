// Edge Function: sends queued Discord messages. Called every minute by the
// database when something is due (see the discord_messages migration).
//
// Secrets it reads: DISCORD_BOT_TOKEN (set by the owner in Supabase, Edge
// Functions > Secrets). SUPABASE_URL and SUPABASE_SECRET_KEYS are provided by
// Supabase.
//
// It has JWT checks off, so it is deployed under a long random name that only the
// database knows (private.settings, "sender_name"): never under this folder's
// name, and never write the name in the repo. It takes no input and returns no
// data. A call can only send messages that were already due, once.
import {
  type ButtonRemoval,
  type ChannelPost,
  type Outcome,
  type QueuedMessage,
  runBatch,
  runButtonRemovals,
  runPosts,
} from "./sender.ts";

declare const EdgeRuntime: { waitUntil(work: Promise<unknown>): void };

function requireEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`${name} is not set`);
  return value;
}

async function rpc(name: string, args: Record<string, unknown>): Promise<unknown> {
  const secretKey = (JSON.parse(requireEnv("SUPABASE_SECRET_KEYS")) as Record<string, string>)["default"];
  const res = await fetch(`${requireEnv("SUPABASE_URL")}/rest/v1/rpc/${name}`, {
    method: "POST",
    // The new secret keys go in "apikey" only, never in "Authorization".
    headers: { apikey: secretKey, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  if (!res.ok) throw new Error(`${name} failed: ${res.status} ${await res.text()}`);
  return res.json();
}

async function work(): Promise<void> {
  // Checked before taking a batch, so a missing token doesn't use up tries.
  const botToken = requireEnv("DISCORD_BOT_TOKEN");
  // Each part on its own: a problem with one doesn't hold up the others.
  const results = await Promise.allSettled([
    sendMessages(botToken),
    sendPosts(botToken),
    removeOldButtons(botToken),
  ]);
  for (const r of results) {
    if (r.status === "rejected") console.error("send-discord-messages:", r.reason?.message);
  }
}

const problem = (result: Outcome) => ({
  p_outcome: result.outcome,
  p_error: result.outcome === "sent" ? null : result.error,
  p_retry_after_seconds: result.outcome === "retry" ? (result.retryAfterSeconds ?? null) : null,
});

function sendPosts(botToken: string): Promise<void> {
  return runPosts({
    fetch,
    botToken,
    claim: async () => (await rpc("claim_channel_posts", { p_limit: 5 })) as ChannelPost[],
    finish: async (post: ChannelPost, result: Outcome) => {
      await rpc("finish_channel_post", {
        p_id: post.id,
        p_attempt: post.attempt,
        ...problem(result),
        p_discord_message_id: result.outcome === "sent" ? (result.messageId ?? null) : null,
      });
    },
  });
}

function sendMessages(botToken: string): Promise<void> {
  return runBatch({
    fetch,
    botToken,
    claim: async () => (await rpc("claim_discord_messages", { p_limit: 10 })) as QueuedMessage[],
    finish: async (message: QueuedMessage, result: Outcome) => {
      await rpc("finish_discord_message", {
        p_id: message.id,
        p_attempt: message.attempt,
        ...problem(result),
        // Only for a message with buttons: where it is, to remove them later.
        ...(result.outcome === "sent" && result.channelId
          ? { p_channel_id: result.channelId, p_discord_message_id: result.messageId }
          : {}),
      });
    },
  });
}

function removeOldButtons(botToken: string): Promise<void> {
  return runButtonRemovals({
    fetch,
    botToken,
    claim: async () => (await rpc("claim_button_removals", { p_limit: 10 })) as ButtonRemoval[],
    finish: async (item: ButtonRemoval, result: Outcome) => {
      await rpc("finish_button_removal", { p_id: item.id, p_attempt: item.attempt, ...problem(result) });
    },
  });
}

Deno.serve((req) => {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  // Answer at once and finish in the background: the database only waits 5 s.
  EdgeRuntime.waitUntil(work().catch((e) => console.error("send-discord-messages:", e.message)));
  return new Response(null, { status: 202 });
});

// Sends one batch of queued messages as the Discord bot. No Deno-specific
// code here, so it can be tested with plain Node (sender.test.ts).

export type QueuedMessage = { id: string; discord_id: string; body: string; attempt: number };

export type Outcome =
  | { outcome: "sent" }
  | { outcome: "failed"; error: string }
  // stop: the problem affects every message (rate limit, bad token), so leave
  // the rest of the batch for later instead of repeating the same refusal.
  | { outcome: "retry"; error: string; retryAfterSeconds?: number; stop: boolean };

export type Deps = {
  fetch: typeof fetch;
  botToken: string;
  claim: () => Promise<QueuedMessage[]>;
  finish: (message: QueuedMessage, result: Outcome) => Promise<void>;
};

const API = "https://discord.com/api/v10";
const TIMEOUT_MS = 8000;
const SUPPRESS_EMBEDS = 1 << 2; // no link preview box under the message

// Discord error codes that mean this person can't be reached by the bot.
// 10013 unknown user, 50007 can't message this user (DMs off or bot blocked),
// 50278 no server in common.
const UNREACHABLE = new Set([10013, 50007, 50278]);
const OPENING_DMS_TOO_FAST = 40003;

async function readProblem(res: Response): Promise<Outcome> {
  const data = (await res.json().catch(() => ({}))) as { code?: number; retry_after?: number };
  const code = typeof data.code === "number" ? data.code : 0;

  if (UNREACHABLE.has(code)) return { outcome: "failed", error: `discord_${code}` };
  if (res.status === 429 || code === OPENING_DMS_TOO_FAST) {
    const wait = Number(data.retry_after ?? res.headers.get("retry-after") ?? 0);
    return {
      outcome: "retry",
      error: code ? `discord_${code}` : "discord_rate_limit",
      retryAfterSeconds: Number.isFinite(wait) ? Math.ceil(wait) : undefined,
      stop: true,
    };
  }
  if (res.status === 401) return { outcome: "retry", error: "discord_bad_token", stop: true };
  if (res.status >= 500) return { outcome: "retry", error: `discord_http_${res.status}`, stop: false };
  return { outcome: "failed", error: code ? `discord_${code}` : `discord_http_${res.status}` };
}

export async function sendOne(message: QueuedMessage, deps: Pick<Deps, "fetch" | "botToken">): Promise<Outcome> {
  const post = (path: string, body: unknown) =>
    deps.fetch(`${API}${path}`, {
      method: "POST",
      headers: {
        Authorization: `Bot ${deps.botToken}`,
        "Content-Type": "application/json",
        // Discord requires this shape: DiscordBot (url, version).
        "User-Agent": "DiscordBot (https://signup-app-neon.vercel.app, 1)",
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });

  try {
    // Opens the conversation, or returns the one that already exists.
    const channelRes = await post("/users/@me/channels", { recipient_id: message.discord_id });
    if (!channelRes.ok) return await readProblem(channelRes);
    const channel = (await channelRes.json()) as { id: string };

    const sendRes = await post(`/channels/${channel.id}/messages`, {
      content: message.body,
      allowed_mentions: { parse: [] }, // text like @everyone never pings anyone
      flags: SUPPRESS_EMBEDS,
      // If a retry repeats a message Discord already took a few minutes ago,
      // it returns that one instead of sending it twice. 25 characters at most.
      nonce: message.id.replaceAll("-", "").slice(0, 25),
      enforce_nonce: true,
    });
    if (!sendRes.ok) return await readProblem(sendRes);
    return { outcome: "sent" };
  } catch (e) {
    const timedOut = e instanceof Error && e.name === "TimeoutError";
    return { outcome: "retry", error: timedOut ? "discord_timeout" : "discord_network", stop: false };
  }
}

export async function runBatch(deps: Deps): Promise<void> {
  const messages = await deps.claim();
  let stopped: Extract<Outcome, { outcome: "retry" }> | null = null;
  for (const message of messages) {
    // One at a time on purpose: it keeps well under Discord's limits.
    const result: Outcome = stopped ?? (await sendOne(message, deps));
    await deps.finish(message, result);
    if (result.outcome === "retry" && result.stop) stopped = result;
  }
}

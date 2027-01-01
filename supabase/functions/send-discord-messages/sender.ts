// Sends one batch of queued messages as the Discord bot. No Deno-specific
// code here, so it can be tested with plain Node (sender.test.ts).

export type QueuedMessage = {
  id: string;
  discord_id: string;
  body: string;
  attempt: number;
  // Buttons and what goes below them, in Discord's own format. The database writes them.
  components?: unknown[] | null;
};

// A sent message whose buttons are no use any more. body is what it should say.
export type ButtonRemoval = {
  id: string;
  channel_id: string;
  discord_message_id: string;
  body: string;
  attempt: number;
};

// A post in the group's channel. With discord_message_id it is edited in place.
export type ChannelPost = {
  id: string;
  channel_id: string;
  discord_message_id: string | null;
  body: string;
  attempt: number;
};

export type Outcome =
  | { outcome: "sent"; messageId?: string; channelId?: string }
  | { outcome: "failed"; error: string }
  // stop: the problem affects every message (rate limit, bad token), so leave
  // the rest of the batch for later instead of repeating the same refusal.
  | { outcome: "retry"; error: string; retryAfterSeconds?: number; stop: boolean };

type Discord = { fetch: typeof fetch; botToken: string };
export type Deps<T = QueuedMessage> = Discord & {
  claim: () => Promise<T[]>;
  finish: (item: T, result: Outcome) => Promise<void>;
};

const API = "https://discord.com/api/v10";
const TIMEOUT_MS = 8000;
const SUPPRESS_EMBEDS = 1 << 2; // no link preview box under the message
// Discord's newer format: the message is a list of parts, so text can go below
// the buttons. It never has link previews. Once set, it can't be taken off.
const IN_PARTS = 1 << 15;
const TEXT = 10;
const text = (content: string) => ({ type: TEXT, content });

// Discord error codes that mean this person can't be reached by the bot.
// 10013 unknown user, 50007 can't message this user (DMs off or bot blocked),
// 50278 no server in common.
const UNREACHABLE = new Set([10013, 50007, 50278]);
const OPENING_DMS_TOO_FAST = 40003;
// 50001 no access to the channel, 50013 missing permission: somebody may fix
// that in the server's settings, so try again later.
const FIXABLE = new Set([50001, 50013]);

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
  if (FIXABLE.has(code)) return { outcome: "retry", error: `discord_${code}`, stop: false };
  if (res.status >= 500) return { outcome: "retry", error: `discord_http_${res.status}`, stop: false };
  return { outcome: "failed", error: code ? `discord_${code}` : `discord_http_${res.status}` };
}

function call(deps: Discord, method: "POST" | "PATCH", path: string, body: unknown): Promise<Response> {
  return deps.fetch(`${API}${path}`, {
    method,
    headers: {
      Authorization: `Bot ${deps.botToken}`,
      "Content-Type": "application/json",
      // Discord requires this shape: DiscordBot (url, version).
      "User-Agent": "DiscordBot (https://signup-app-neon.vercel.app, 1)",
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
}

function noAnswer(e: unknown): Outcome {
  const timedOut = e instanceof Error && e.name === "TimeoutError";
  return { outcome: "retry", error: timedOut ? "discord_timeout" : "discord_network", stop: false };
}

// If a retry repeats a message Discord already took a few minutes ago, it
// returns that one instead of sending it twice. 25 characters at most.
const nonce = (id: string) => ({ nonce: id.replaceAll("-", "").slice(0, 25), enforce_nonce: true });

export async function sendOne(message: QueuedMessage, deps: Discord): Promise<Outcome> {
  const post = (path: string, body: unknown) => call(deps, "POST", path, body);
  try {
    // Opens the conversation, or returns the one that already exists.
    const channelRes = await post("/users/@me/channels", { recipient_id: message.discord_id });
    if (!channelRes.ok) return await readProblem(channelRes);
    const channel = (await channelRes.json()) as { id: string };

    const sendRes = await post(`/channels/${channel.id}/messages`, {
      allowed_mentions: { parse: [] }, // text like @everyone never pings anyone
      ...nonce(message.id),
      ...(message.components
        ? { flags: IN_PARTS, components: [text(message.body), ...message.components] }
        : { flags: SUPPRESS_EMBEDS, content: message.body }),
    });
    if (!sendRes.ok) return await readProblem(sendRes);
    if (!message.components) return { outcome: "sent" };
    // Where it is, so its buttons can be removed later.
    const { id } = (await sendRes.json()) as { id: string };
    return { outcome: "sent", messageId: id, channelId: channel.id };
  } catch (e) {
    return noAnswer(e);
  }
}

export async function sendPost(post: ChannelPost, deps: Discord): Promise<Outcome> {
  const path = `/channels/${post.channel_id}/messages`;
  const content = { content: post.body, allowed_mentions: { parse: [] } }; // never pings
  try {
    const res = post.discord_message_id
      ? await call(deps, "PATCH", `${path}/${post.discord_message_id}`, content)
      : await call(deps, "POST", path, { ...content, flags: SUPPRESS_EMBEDS, ...nonce(post.id) });
    if (!res.ok) return await readProblem(res);
    const { id } = (await res.json()) as { id: string };
    return { outcome: "sent", messageId: id };
  } catch (e) {
    return noAnswer(e);
  }
}

export async function removeButtons(item: ButtonRemoval, deps: Discord): Promise<Outcome> {
  try {
    const res = await call(deps, "PATCH", `/channels/${item.channel_id}/messages/${item.discord_message_id}`, {
      // Also moves a message from before the newer format to it: then Discord
      // wants the old fields emptied.
      flags: IN_PARTS,
      content: null,
      embeds: [],
      components: [text(item.body)],
      allowed_mentions: { parse: [] },
    });
    return res.ok ? { outcome: "sent" } : await readProblem(res);
  } catch (e) {
    return noAnswer(e);
  }
}

export const runBatch = (deps: Deps) => run(deps, sendOne);
export const runPosts = (deps: Deps<ChannelPost>) => run(deps, sendPost);
export const runButtonRemovals = (deps: Deps<ButtonRemoval>) => run(deps, removeButtons);

async function run<T>(deps: Deps<T>, send: (item: T, deps: Discord) => Promise<Outcome>): Promise<void> {
  const messages = await deps.claim();
  let stopped: Extract<Outcome, { outcome: "retry" }> | null = null;
  for (const message of messages) {
    // One at a time on purpose: it keeps well under Discord's limits.
    const result: Outcome = stopped ?? (await send(message, deps));
    await deps.finish(message, result);
    if (result.outcome === "retry" && result.stop) stopped = result;
  }
}

// Answers a tap on a button in a Discord message. No Deno-specific code here,
// so it can be tested with plain Node (taps.test.ts).
//
// Discord's rules: check the signature on every request (it also sends wrong
// ones on purpose, and drops the address if they're accepted), and answer
// within 3 seconds.

// What the message should look like now. The database writes both.
export type Answer = { content: string; components: unknown[] };

export type Deps = {
  fetch: typeof fetch;
  publicKey: string; // the Discord application's Public Key, in hex
  // characterId only comes with the buttons that sign somebody up.
  answer: (messageId: string, discordId: string, action: string, characterId?: string) => Promise<Answer>;
  // Keeps work going after the response is sent.
  later: (work: Promise<unknown>) => void;
  patienceMs?: number;
};

type Interaction = {
  type: number;
  application_id: string;
  token: string;
  data?: { custom_id?: string };
  message?: { flags?: number }; // the message with the button
  user?: { id: string }; // in a direct message
  member?: { user?: { id: string } }; // in a server
};

const API = "https://discord.com/api/v10";
const PING = 1;
const BUTTON = 3;
const PONG = 1;
const NEW_MESSAGE = 4;
const EDIT_LATER = 6;
const EDIT_NOW = 7;
const ONLY_FOR_THEM = 1 << 6;
const IN_PARTS = 1 << 15; // Discord's newer format, see sender.ts
const TEXT = 10;
const ID = "([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})";
const SIMPLE = new RegExp(`^(take|no|leave|switch|keep|cant|giveup|keepseat):${ID}$`); // action:message
const SIGNUP = new RegExp(`^(signup|wait|swap|stay):${ID}:${ID}$`); // action:message:character

// The database function that answers a button.
export function answeredBy(action: string, characterId?: string): string {
  if (characterId) return "answer_signup_message";
  return ["cant", "giveup", "keepseat"].includes(action) ? "answer_reminder_message" : "answer_waitlist_message";
}

const FAILED = {
  content: "Something went wrong. Check your signup on the site, with the link in the message.",
  flags: ONLY_FOR_THEM,
};

const reply = (type: number, data?: unknown) => Response.json(data ? { type, data } : { type });
// The message keeps the format it was sent in. Neither ever pings.
const edited = (a: Answer, inParts: boolean) => ({
  ...(inParts ? { flags: IN_PARTS, components: [{ type: TEXT, content: a.content }, ...a.components] } : a),
  allowed_mentions: { parse: [] },
});

function fromHex(hex: string, bytes: number): Uint8Array<ArrayBuffer> | null {
  if (hex.length !== bytes * 2 || !/^[0-9a-f]+$/i.test(hex)) return null;
  return Uint8Array.from(hex.match(/../g)!, (pair) => parseInt(pair, 16));
}

// Discord signs the timestamp followed by the body, exactly as sent.
export async function isFromDiscord(req: Request, body: string, publicKey: string): Promise<boolean> {
  const signature = fromHex(req.headers.get("x-signature-ed25519") ?? "", 64);
  const timestamp = req.headers.get("x-signature-timestamp");
  const rawKey = fromHex(publicKey.trim(), 32);
  if (!rawKey) throw new Error("DISCORD_PUBLIC_KEY isn't a 64-character hex key");
  if (!signature || !timestamp) return false;
  const key = await crypto.subtle.importKey("raw", rawKey, { name: "Ed25519" }, false, ["verify"]);
  return crypto.subtle.verify({ name: "Ed25519" }, key, signature, new TextEncoder().encode(timestamp + body));
}

export async function handle(req: Request, deps: Deps): Promise<Response> {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  const body = await req.text();
  if (!(await isFromDiscord(req, body, deps.publicKey))) return new Response("bad signature", { status: 401 });

  const tap = JSON.parse(body) as Interaction;
  if (tap.type === PING) return reply(PONG);

  const match = SIMPLE.exec(tap.data?.custom_id ?? "") ?? SIGNUP.exec(tap.data?.custom_id ?? "");
  const discordId = tap.user?.id ?? tap.member?.user?.id;
  if (tap.type !== BUTTON || !match || !discordId) return new Response(null, { status: 400 });

  const inParts = ((tap.message?.flags ?? 0) & IN_PARTS) !== 0;
  const result = deps.answer(match[2], discordId, match[1], match[3]).then(
    (answer) => ({ ok: true as const, answer }),
    (e) => {
      console.error("discord-buttons:", e instanceof Error ? e.message : "unknown error");
      return { ok: false as const };
    },
  );
  let timer: ReturnType<typeof setTimeout> | undefined;
  const slow = new Promise<null>((resolve) => {
    timer = setTimeout(() => resolve(null), deps.patienceMs ?? 1500);
  });
  const quick = await Promise.race([result, slow]);
  clearTimeout(timer);
  if (quick) return quick.ok ? reply(EDIT_NOW, edited(quick.answer, inParts)) : reply(NEW_MESSAGE, FAILED);

  // Slow database: tell Discord the tap arrived, and change the message when
  // it's done. The token in the address allows that for 15 minutes.
  deps.later(
    result.then(async (r) => {
      const url = `${API}/webhooks/${tap.application_id}/${tap.token}`;
      const res = await deps.fetch(r.ok ? `${url}/messages/@original` : url, {
        method: r.ok ? "PATCH" : "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(r.ok ? edited(r.answer, inParts) : FAILED),
      });
      if (!res.ok) console.error("discord-buttons: late answer refused,", res.status);
    }).catch(() => console.error("discord-buttons: late answer not sent")),
  );
  return reply(EDIT_LATER);
}

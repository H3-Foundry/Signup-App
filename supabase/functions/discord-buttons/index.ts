// Edge Function: Discord calls this when somebody taps a button in a message
// from the bot (see the migrations discord_buttons and signup_buttons).
//
// Secrets it reads: DISCORD_PUBLIC_KEY (set by the owner in Supabase, Edge
// Functions > Secrets; from the Discord application's General Information page).
// SUPABASE_URL and SUPABASE_SECRET_KEYS are provided by Supabase.
//
// JWT checks are off, because Discord can't send one; the signature check in
// taps.ts takes their place. Deployed under a long random name that only Discord
// is told: never under this folder's name, and never write the name in the repo.
import { type Answer, handle } from "./taps.ts";

declare const EdgeRuntime: { waitUntil(work: Promise<unknown>): void };

function requireEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`${name} is not set`);
  return value;
}

async function answer(messageId: string, discordId: string, action: string, characterId?: string): Promise<Answer> {
  const name = characterId ? "answer_signup_message" : "answer_waitlist_message";
  const secretKey = (JSON.parse(requireEnv("SUPABASE_SECRET_KEYS")) as Record<string, string>)["default"];
  const res = await fetch(`${requireEnv("SUPABASE_URL")}/rest/v1/rpc/${name}`, {
    method: "POST",
    // The new secret keys go in "apikey" only, never in "Authorization".
    headers: { apikey: secretKey, "Content-Type": "application/json" },
    // Without a character, JSON.stringify leaves p_character_id out.
    body: JSON.stringify({ p_message_id: messageId, p_discord_id: discordId, p_action: action, p_character_id: characterId }),
  });
  if (!res.ok) throw new Error(`${name} failed: ${res.status} ${await res.text()}`);
  return res.json();
}

Deno.serve(async (req) => {
  try {
    return await handle(req, {
      fetch,
      publicKey: requireEnv("DISCORD_PUBLIC_KEY"),
      answer,
      later: (work) => EdgeRuntime.waitUntil(work),
    });
  } catch (e) {
    console.error("discord-buttons:", e instanceof Error ? e.message : "unknown error");
    return new Response(null, { status: 500 });
  }
});

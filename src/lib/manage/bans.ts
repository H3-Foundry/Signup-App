// Reads for Manage > Bans. The database functions and row-level security
// return only what the signed-in DM or admin may see: a DM's own bans, and
// the names on the global list.
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Manager } from "./data";

const NO_SUCH_FUNCTION = "PGRST202";

export type BanScope = "campaign" | "all_of_dm" | "global";

export type Ban = {
  id: string;
  player_name: string;
  scope: BanScope;
  campaign_name: string | null;
  dm_name: string | null;
  // Null for a DM looking at the global list.
  reason: string | null;
  set_by_name: string | null;
  set_at: string | null;
  can_lift: boolean;
};

export type BannablePlayer = { id: string; display_name: string; characters: string | null };

// A place in an upcoming session that a ban or block would take away.
export type LostPlace = {
  title: string;
  starts_at: string;
  venue_timezone: string;
  signup_status: "confirmed" | "waitlist";
};

// Null on a database without the migration (20261229010000): no Bans tab.
export async function loadBans(supabase: SupabaseClient): Promise<Ban[] | null> {
  const { data, error } = await supabase.rpc("list_bans");
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) throw new Error(`Couldn't load bans: ${error.message}`);
  return (data ?? []) as Ban[];
}

// For the tab row, where a failed read must not break the page.
export async function bansAvailable(supabase: SupabaseClient): Promise<boolean> {
  const { error } = await supabase.rpc("list_bans").limit(1);
  if (error && error.code !== NO_SUCH_FUNCTION) console.error("Couldn't check bans:", error.message);
  return !error;
}

export async function loadBannablePlayers(supabase: SupabaseClient): Promise<BannablePlayer[]> {
  const { data, error } = await supabase.rpc("list_bannable_players");
  if (error) throw new Error(`Couldn't load players: ${error.message}`);
  return (data ?? []) as BannablePlayer[];
}

export type ManagedCharacter = {
  id: string;
  name: string;
  player_name: string;
  campaign_name: string;
  blocked: boolean;
  blocked_at: string | null;
  blocked_by_name: string | null;
};

type CharacterRow = {
  id: string;
  name: string;
  owner_id: string;
  dm_blocked: boolean;
  dm_blocked_by: string | null;
  dm_blocked_at: string | null;
  campaigns: { name: string } | null;
};

// Characters in the campaigns this user runs (admins: in any campaign).
export async function loadManagedCharacters(supabase: SupabaseClient, m: Manager): Promise<ManagedCharacter[]> {
  let query = supabase
    .from("characters")
    .select("id, name, owner_id, dm_blocked, dm_blocked_by, dm_blocked_at, campaigns(name)")
    .not("campaign_id", "is", null);
  // Row-level security also lets a DM read their own characters elsewhere.
  if (m.role !== "admin") {
    if (m.staffOf.size === 0) return [];
    query = query.in("campaign_id", [...m.staffOf]);
  }
  const [characters, players, dms] = await Promise.all([
    query.overrideTypes<CharacterRow[], { merge: false }>(),
    loadBannablePlayers(supabase),
    supabase.rpc("list_dms"),
  ]);
  if (characters.error) throw new Error(`Couldn't load characters: ${characters.error.message}`);
  if (dms.error) throw new Error(`Couldn't load the DM list: ${dms.error.message}`);
  const playerNames = new Map(players.map((p) => [p.id, p.display_name]));
  const dmNames = new Map(
    ((dms.data ?? []) as { id: string; display_name: string }[]).map((d) => [d.id, d.display_name]),
  );
  return (characters.data ?? [])
    .map((c) => ({
      id: c.id,
      name: c.name,
      player_name: c.owner_id === m.userId ? "you" : (playerNames.get(c.owner_id) ?? "unknown player"),
      campaign_name: c.campaigns?.name ?? "Unknown campaign",
      blocked: c.dm_blocked,
      blocked_at: c.dm_blocked_at,
      blocked_by_name: c.dm_blocked_by ? (dmNames.get(c.dm_blocked_by) ?? null) : null,
    }))
    .sort((a, b) => a.campaign_name.localeCompare(b.campaign_name) || a.name.localeCompare(b.name));
}

// Reads for the profile page. Every query runs as the signed-in player, so
// row-level security limits them to the player's own profile and characters.
import type { SupabaseClient } from "@supabase/supabase-js";

export type Profile = {
  display_name: string;
  discord_username: string | null;
  role: "player" | "dm" | "admin";
};

export type Character = {
  id: string;
  name: string;
  species: string | null;
  campaign_id: string | null;
  active: boolean;
  dm_blocked: boolean;
  total_level: number;
  classes_text: string | null;
};

export type CampaignOption = { id: string; name: string };

export async function loadProfile(supabase: SupabaseClient, userId: string) {
  const { data, error } = await supabase
    .from("profiles")
    .select("display_name, discord_username, role")
    .eq("id", userId)
    .maybeSingle<Profile>();
  if (error) throw new Error(`Couldn't load your profile: ${error.message}`);
  return data;
}

// character_summary is security_invoker, so RLS on characters applies. DMs and
// admins can also read other players' characters in campaigns they run, which
// is why this filters on owner_id rather than relying on RLS alone.
export async function loadCharacters(supabase: SupabaseClient, userId: string) {
  const { data, error } = await supabase
    .from("character_summary")
    .select("id, name, species, campaign_id, active, dm_blocked, total_level, classes_text")
    .eq("owner_id", userId)
    .order("active", { ascending: false })
    .order("name", { ascending: true })
    .overrideTypes<Character[], { merge: false }>();
  if (error) throw new Error(`Couldn't load your characters: ${error.message}`);
  return data ?? [];
}

export async function loadCampaignOptions(supabase: SupabaseClient) {
  const { data, error } = await supabase
    .from("campaigns")
    .select("id, name")
    .order("name", { ascending: true })
    .overrideTypes<CampaignOption[], { merge: false }>();
  if (error) throw new Error(`Couldn't load campaigns: ${error.message}`);
  return data ?? [];
}

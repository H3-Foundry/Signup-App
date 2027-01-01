// Reads for the profile page. Every query runs as the signed-in player, so
// row-level security limits them to the player's own profile and characters.
import type { SupabaseClient } from "@supabase/supabase-js";
import { DEFAULT_TIME_FORMAT, isTimeFormat, type TimeFormat } from "@/lib/time/format-pref";

export type Profile = {
  display_name: string;
  discord_username: string | null;
  role: "player" | "dm" | "admin";
  time_format: TimeFormat;
  // Null when this database doesn't have the settings yet: the page then
  // leaves them out.
  waitlist: WaitlistSettings | null;
  messages: MessageSettings | null;
};

export type WaitlistSettings = { waitlist_auto_seat: boolean; waitlist_overnight: boolean };

export type MessageSettings = {
  notify_openings: boolean;
  notify_seats: boolean;
  // Null = don't show the switch.
  notify_signups: boolean | null; // null only if the database doesn't have it yet
  notify_games: boolean | null; // null only if the database doesn't have it yet
  notify_reminders: boolean | null; // DMs and admins
  notify_attendance: boolean | null; // DMs and admins
  notify_new_users: boolean | null; // admins
  notify_problems: boolean | null; // admins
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
  classes: CharacterClass[]; // in the order they were taken
};

export type CharacterClass = { class_name: string; class_level: number; subclass: string | null };

export type CampaignOption = {
  id: string;
  name: string;
  status_label: string;
  allows_signups: boolean;
};

type ProfileRow = Pick<Profile, "display_name" | "discord_username" | "role"> & { time_format: string } &
  Partial<WaitlistSettings & MessageSettings>;

// The player's whole row in one read. "*" and not a list of columns, because a
// database without the newest settings refuses a list that names them.
export async function loadProfile(supabase: SupabaseClient, userId: string): Promise<Profile | null> {
  const { data: p, error } = await supabase
    .from("profiles")
    .select("*")
    .eq("id", userId)
    .maybeSingle<ProfileRow>();
  if (error) throw new Error(`Couldn't load your profile: ${error.message}`);
  if (!p) return null;
  return {
    display_name: p.display_name,
    discord_username: p.discord_username,
    role: p.role,
    time_format: isTimeFormat(p.time_format) ? p.time_format : DEFAULT_TIME_FORMAT,
    waitlist:
      p.waitlist_auto_seat === undefined || p.waitlist_overnight === undefined
        ? null
        : { waitlist_auto_seat: p.waitlist_auto_seat, waitlist_overnight: p.waitlist_overnight },
    messages:
      p.notify_openings === undefined || p.notify_seats === undefined
        ? null
        : {
            notify_openings: p.notify_openings,
            notify_seats: p.notify_seats,
            notify_signups: p.notify_signups ?? null,
            notify_games: p.notify_games ?? null,
            notify_reminders: p.role === "player" ? null : (p.notify_reminders ?? null),
            notify_attendance: p.role === "player" ? null : (p.notify_attendance ?? null),
            notify_new_users: p.role === "admin" ? (p.notify_new_users ?? null) : null,
            notify_problems: p.role === "admin" ? (p.notify_problems ?? null) : null,
          },
  };
}

// character_summary is security_invoker, so RLS on characters applies. DMs and
// admins can also read other players' characters in campaigns they run, which
// is why this filters on owner_id rather than relying on RLS alone.
export async function loadCharacters(supabase: SupabaseClient, userId: string): Promise<Character[]> {
  const { data, error } = await supabase
    .from("character_summary")
    .select("id, name, species, campaign_id, active, dm_blocked, total_level, classes_text")
    .eq("owner_id", userId)
    .order("active", { ascending: false })
    .order("name", { ascending: true })
    .overrideTypes<Omit<Character, "classes">[], { merge: false }>();
  if (error) throw new Error(`Couldn't load your characters: ${error.message}`);
  if (!data?.length) return [];

  const classes = await supabase
    .from("character_classes")
    .select("character_id, class_name, class_level, subclass")
    .in("character_id", data.map((c) => c.id))
    .order("position", { ascending: true })
    .overrideTypes<(CharacterClass & { character_id: string })[], { merge: false }>();
  if (classes.error) throw new Error(`Couldn't load your characters' classes: ${classes.error.message}`);
  return data.map((c): Character => ({
    ...c,
    classes: (classes.data ?? []).filter((x) => x.character_id === c.id),
  }));
}

// The player's characters that can still move to another campaign. Null when
// this database doesn't have moving, copying and "no campaign" yet (the page
// then leaves all three out).
export async function loadMovableCharacters(supabase: SupabaseClient): Promise<Set<string> | null> {
  const { data, error } = await supabase.rpc("my_movable_characters");
  if (error) {
    if (error.code === "PGRST202") return null;
    throw new Error(`Couldn't load which characters can move: ${error.message}`);
  }
  return new Set((data ?? []) as string[]);
}

type CampaignRow = {
  id: string;
  name: string;
  campaign_statuses: { label: string; allows_signups: boolean } | null;
};

// All campaigns with their status. The page names each character's campaign
// (whatever its status) and offers only campaigns that allow signups when
// adding a character.
export async function loadCampaignOptions(supabase: SupabaseClient): Promise<CampaignOption[]> {
  const { data, error } = await supabase
    .from("campaigns")
    .select("id, name, campaign_statuses(label, allows_signups)")
    .order("name", { ascending: true })
    .overrideTypes<CampaignRow[], { merge: false }>();
  if (error) throw new Error(`Couldn't load campaigns: ${error.message}`);
  return (data ?? []).map((c) => ({
    id: c.id,
    name: c.name,
    status_label: c.campaign_statuses?.label ?? "Unknown",
    allows_signups: c.campaign_statuses?.allows_signups ?? false,
  }));
}

export type TestMessage = { state: "pending" | "sending" | "sent" | "failed" | "expired"; last_error: string | null };

// The player's latest Discord test message, or null if they never sent one.
// "unavailable" means this database doesn't have the message queue yet, so
// the page leaves the whole section out.
export async function loadLatestTestMessage(
  supabase: SupabaseClient,
  userId: string,
): Promise<TestMessage | null | "unavailable"> {
  const { data, error } = await supabase
    .from("discord_messages")
    .select("state, last_error")
    .eq("profile_id", userId)
    .eq("kind", "test")
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle<TestMessage>();
  if (error) {
    console.error("discord_messages:", error.message);
    return "unavailable";
  }
  return data;
}

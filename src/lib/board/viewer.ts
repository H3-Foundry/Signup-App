// What the board needs to know about the signed-in player, to show a signup
// form or a cancel button on each session. Every query runs as the player, so
// row-level security limits them to the player's own characters and signups.
// The database (claim_seat, cancel_signup) re-checks every rule; this only
// decides what to show.
import type { SupabaseClient } from "@supabase/supabase-js";

export type ViewerCharacter = {
  id: string;
  name: string;
  campaign_id: string | null;
  active: boolean;
  dm_blocked: boolean;
};

export type ViewerSignup = {
  id: string;
  session_id: string;
  character_id: string;
  status: "confirmed" | "waitlist";
};

export type Viewer = {
  characters: ViewerCharacter[];
  // Live (not cancelled) signups for the sessions on the board, by session id.
  signups: Map<string, ViewerSignup>;
  // Open waitlist offers to this player, by signup id: the deadline.
  offers: Map<string, string>;
  // False on a database that doesn't have timed offers yet: a freed seat is
  // then first come, first served, and the board says so.
  offersLive: boolean;
  // Campaign id -> whether its status allows signups.
  campaignOpen: Map<string, boolean>;
  // Sessions with a priority window that aren't open to everyone yet: when
  // signup opens for this player, and why if that's early. Empty on a database
  // without early signup; the general opening then applies.
  openings: Map<string, Opening>;
};

export type Opening = { opens_at: string; early: "regular" | "everyone" | null };

type CampaignRow = { id: string; campaign_statuses: { allows_signups: boolean } | null };

export async function loadViewer(
  supabase: SupabaseClient,
  userId: string,
  sessionIds: string[],
): Promise<Viewer> {
  const [chars, signups, offers, campaigns, openings] = await Promise.all([
    // character_summary is security_invoker; DMs can also read their
    // campaigns' characters, so filter on owner_id explicitly.
    supabase
      .from("character_summary")
      .select("id, name, campaign_id, active, dm_blocked")
      .eq("owner_id", userId)
      .order("name", { ascending: true })
      .overrideTypes<ViewerCharacter[], { merge: false }>(),
    // Session managers can read other players' signups too, hence player_id.
    supabase
      .from("signups")
      .select("id, session_id, character_id, status")
      .eq("player_id", userId)
      .neq("status", "cancelled")
      .in("session_id", sessionIds)
      .overrideTypes<ViewerSignup[], { merge: false }>(),
    // May include other players' offers for a session manager; only the ones
    // for this player's own signups are looked up.
    supabase
      .from("waitlist_offers")
      .select("signup_id, expires_at")
      .eq("outcome", "open")
      .in("session_id", sessionIds)
      .overrideTypes<{ signup_id: string; expires_at: string }[], { merge: false }>(),
    supabase
      .from("campaigns")
      .select("id, campaign_statuses(allows_signups)")
      .overrideTypes<CampaignRow[], { merge: false }>(),
    supabase.rpc("my_signup_openings", { p_session_ids: sessionIds }),
  ]);
  if (chars.error) throw new Error(`Couldn't load your characters: ${chars.error.message}`);
  if (signups.error) throw new Error(`Couldn't load your signups: ${signups.error.message}`);
  // Either code means the table doesn't exist (yet) on this database.
  const offersLive = !["PGRST205", "42P01"].includes(offers.error?.code ?? "");
  if (offers.error && offersLive) {
    throw new Error(`Couldn't load your waitlist offers: ${offers.error.message}`);
  }
  if (campaigns.error) throw new Error(`Couldn't load campaigns: ${campaigns.error.message}`);
  // PGRST202: the function doesn't exist (yet) on this database.
  if (openings.error && openings.error.code !== "PGRST202") {
    throw new Error(`Couldn't load when signups open: ${openings.error.message}`);
  }

  return {
    characters: chars.data ?? [],
    signups: new Map((signups.data ?? []).map((s) => [s.session_id, s])),
    offers: new Map((offers.data ?? []).map((o) => [o.signup_id, o.expires_at])),
    offersLive,
    campaignOpen: new Map(
      (campaigns.data ?? []).map((c) => [c.id, c.campaign_statuses?.allows_signups ?? false]),
    ),
    openings: new Map(
      ((openings.data ?? []) as ({ session_id: string } & Opening)[]).map((o) => [o.session_id, o]),
    ),
  };
}

// Reads past sessions and their recaps. Uses the public session_board view
// (no login needed; drafts are hidden there) and the campaigns table, which
// RLS lets anyone read.
import { createClient } from "@/lib/supabase/server";

export type PastSession = {
  id: string;
  campaign_id: string;
  campaign_name: string;
  title: string;
  starts_at: string;
  ends_at: string;
  venue_timezone: string;
  dm_name: string | null;
  recap: string | null;
};

const PAST_COLUMNS = "id, campaign_id, campaign_name, title, starts_at, ends_at, venue_timezone, dm_name, recap";

// Sessions that have ended, newest first. Cancelled sessions are left out:
// they never happened, so there is nothing to recap. Pass a campaign id to
// list one campaign only, and a limit to take only the most recent few.
export async function loadPastSessions(
  now: Date,
  options: { campaignId?: string; limit?: number } = {},
): Promise<PastSession[]> {
  const supabase = await createClient();
  let query = supabase
    .from("session_board")
    .select(PAST_COLUMNS)
    .lte("ends_at", now.toISOString())
    .eq("status", "published")
    .order("starts_at", { ascending: false });
  if (options.campaignId) query = query.eq("campaign_id", options.campaignId);
  if (options.limit) query = query.limit(options.limit);

  const { data, error } = await query.overrideTypes<PastSession[], { merge: false }>();
  if (error) throw new Error(`Couldn't load past sessions: ${error.message}`);
  return data;
}

// Campaign ids are UUIDs. Checking the shape first means a mistyped URL is a
// plain "not found" instead of a Postgres "invalid input syntax for uuid" error.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type PublicCampaign = {
  id: string;
  name: string;
  description: string | null;
  start_min_level: number | null;
  start_max_level: number | null;
};

export async function loadCampaign(id: string): Promise<PublicCampaign | null> {
  if (!UUID.test(id)) return null;
  const supabase = await createClient();
  const { data, error } = await supabase.from("campaigns").select("id, name, description, start_min_level, start_max_level")
    .eq("id", id)
    .maybeSingle<PublicCampaign>();
  if (error) throw new Error(`Couldn't load the campaign: ${error.message}`);
  return data;
}

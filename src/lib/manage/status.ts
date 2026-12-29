// Reads for Manage > Status. The database functions return rows to admins only.
import type { SupabaseClient } from "@supabase/supabase-js";

const NO_SUCH_FUNCTION = "PGRST202";

export type AppProblem = {
  key: string;
  label: string;
  detail: string | null;
  since: string | null; // null = found just now
  ended_at: string | null; // null = still going on
  timezone: string;
};

export type UnreachablePlayer = {
  profile_id: string;
  player_name: string;
  reason: string;
  failed_at: string;
  timezone: string;
};

export type AppStatus = { problems: AppProblem[]; unreachable: UnreachablePlayer[] };

// Null on a database without the migration (20261230070000).
export async function loadStatus(supabase: SupabaseClient): Promise<AppStatus | null> {
  const [problems, unreachable] = await Promise.all([
    supabase.rpc("list_app_problems"),
    supabase.rpc("list_unreachable_players"),
  ]);
  const error = problems.error ?? unreachable.error;
  if (error?.code === NO_SUCH_FUNCTION) return null;
  if (error) throw new Error(`Couldn't load the status: ${error.message}`);
  return {
    problems: (problems.data ?? []) as AppProblem[],
    unreachable: (unreachable.data ?? []) as UnreachablePlayer[],
  };
}

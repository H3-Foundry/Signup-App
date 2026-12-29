// Player bans: who is banned, from what, and the form to ban someone. DMs see
// their own bans and the names on the global list; admins see everything.
import type { Metadata } from "next";
import { loadBannablePlayers, loadBans, type Ban } from "@/lib/manage/bans";
import { loadManagedCampaigns } from "@/lib/manage/data";
import { BANS } from "@/lib/messages";
import { managerGate } from "../gate";
import { BanPlayerForm, LiftBanForm } from "./BanForms";
import { BansFrame, banDate } from "./BansFrame";

export const metadata: Metadata = { title: "Banned players · D&D Session Signup" };

export default function PlayerBansPage() {
  return (
    <BansFrame tab="players">
      <PlayerBans />
    </BansFrame>
  );
}

async function PlayerBans() {
  const gate = await managerGate("/manage/bans");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  const bans = await loadBans(supabase);
  if (!bans) return <p className="muted">{BANS.unavailable}</p>;
  const [players, campaigns] = await Promise.all([
    loadBannablePlayers(supabase),
    loadManagedCampaigns(supabase, manager),
  ]);

  const coverage = [
    ...campaigns.map((c) => ({ id: c.id, label: c.name })),
    ...(manager.staffOf.size > 0 ? [{ id: "all_of_dm", label: BANS.allMine }] : []),
    ...(manager.role === "admin" ? [{ id: "global", label: BANS.everywhere }] : []),
  ];

  return (
    <>
      {bans.length === 0 ? (
        <p className="muted">{BANS.noBans}</p>
      ) : (
        <ul className="manage-list">
          {bans.map((b) => (
            <BanItem key={b.id} ban={b} />
          ))}
        </ul>
      )}
      <section className="profile-section">
        <h2>Ban a player</h2>
        {players.length === 0 || coverage.length === 0 ? (
          <p className="muted">{BANS.nobodyToBan}</p>
        ) : (
          <BanPlayerForm
            players={players.map((p) => ({
              id: p.id,
              name: p.display_name,
              label: p.characters ? `${p.display_name} (${p.characters})` : p.display_name,
            }))}
            coverage={coverage}
            timeFormat={manager.timeFormat}
          />
        )}
      </section>
    </>
  );
}

function BanItem({ ban: b }: { ban: Ban }) {
  const where =
    b.scope === "global" ? BANS.everywhere : b.scope === "campaign" ? (b.campaign_name ?? "") : BANS.allOf(b.dm_name);
  return (
    <li>
      <p>
        <strong>{b.player_name}</strong> <span className="muted">· {where}</span>
      </p>
      {b.reason && <p className="note-body">{b.reason}</p>}
      {b.set_at && (
        <p className="muted hint">
          {b.set_by_name ? `Set by ${b.set_by_name}, ` : "Set "}
          {banDate(b.set_at)}
        </p>
      )}
      {b.can_lift && <LiftBanForm banId={b.id} name={b.player_name} where={where} />}
    </li>
  );
}

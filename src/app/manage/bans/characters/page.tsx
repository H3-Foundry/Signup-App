// Character blocks: which characters can't sign up, and the form to block one.
// The player can still use, or create, another character.
import type { Metadata } from "next";
import { loadBans, loadManagedCharacters } from "@/lib/manage/bans";
import { BANS } from "@/lib/messages";
import { managerGate } from "../../gate";
import { BlockCharacterForm, UnblockForm } from "../BanForms";
import { BansFrame, banDate } from "../BansFrame";

export const metadata: Metadata = { title: "Blocked characters · D&D Session Signup" };

export default function CharacterBlocksPage() {
  return (
    <BansFrame tab="characters">
      <CharacterBlocks />
    </BansFrame>
  );
}

async function CharacterBlocks() {
  const gate = await managerGate("/manage/bans/characters");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  // Without the migration, blocking wouldn't free the character's seats.
  if (!(await loadBans(supabase))) return <p className="muted">{BANS.unavailable}</p>;
  const characters = await loadManagedCharacters(supabase, manager);
  const blocked = characters.filter((c) => c.blocked);

  const campaigns = new Map<string, { id: string; label: string }[]>();
  for (const c of characters) {
    if (c.blocked) continue;
    const list = campaigns.get(c.campaign_name) ?? [];
    list.push({ id: c.id, label: `${c.name} (${c.player_name})` });
    campaigns.set(c.campaign_name, list);
  }

  return (
    <>
      {blocked.length === 0 ? (
        <p className="muted">{BANS.noBlocks}</p>
      ) : (
        <ul className="manage-list">
          {blocked.map((c) => (
            <li key={c.id}>
              <p>
                <strong>{c.name}</strong> <span className="muted">· {c.player_name} · {c.campaign_name}</span>
              </p>
              {c.blocked_at && (
                <p className="muted hint">
                  {c.blocked_by_name ? `Blocked by ${c.blocked_by_name}, ` : "Blocked "}
                  {banDate(c.blocked_at)}
                </p>
              )}
              <UnblockForm characterId={c.id} name={c.name} />
            </li>
          ))}
        </ul>
      )}
      <section className="profile-section">
        <h2>Block a character</h2>
        {campaigns.size === 0 ? (
          <p className="muted">{BANS.nothingToBlock}</p>
        ) : (
          <BlockCharacterForm
            campaigns={[...campaigns].map(([name, list]) => ({ name, characters: list }))}
            timeFormat={manager.timeFormat}
          />
        )}
      </section>
    </>
  );
}

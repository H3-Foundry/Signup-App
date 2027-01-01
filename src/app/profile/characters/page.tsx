// Profile page, Characters tab: the player's characters (add, edit, move, copy,
// activate, deactivate). Characters are never deleted; deactivate instead.
import type { Metadata } from "next";
import Link from "next/link";
import { isSessionId, sessionCardPath } from "@/lib/board/return-to";
import { nextCopyName } from "@/lib/profile/copy-name";
import { loadCampaignOptions, loadCharacters, loadMovableCharacters } from "@/lib/profile/data";
import { AddCharacterForm, CharacterItem } from "../ProfileForms";
import { ProfileFrame, profileGate } from "../ProfileFrame";

export const metadata: Metadata = { title: "Your characters · D&D Session Signup" };

type SearchParams = Promise<{ [key: string]: string | string[] | undefined }>;

export default function CharactersPage({ searchParams }: { searchParams: SearchParams }) {
  return (
    <ProfileFrame tab="characters">
      <CharactersContent searchParams={searchParams} />
    </ProfileFrame>
  );
}

// ?campaign=<id>&from=<session id> comes from a session card's "Go to your
// profile" link: pre-pick that campaign and return to the card afterwards.
async function CharactersContent({ searchParams }: { searchParams: SearchParams }) {
  const params = await searchParams;
  const returnTo = isSessionId(params.from) ? sessionCardPath(params.from) : null;
  const defaultCampaignId = typeof params.campaign === "string" ? params.campaign : "";

  // Come back with the same campaign and session after signing in.
  const query = new URLSearchParams();
  if (defaultCampaignId) query.set("campaign", defaultCampaignId);
  if (isSessionId(params.from)) query.set("from", params.from);
  const gate = await profileGate(`/profile/characters${query.size > 0 ? `?${query}` : ""}`);
  if (!gate.ok) return gate.node;
  const { supabase, userId } = gate;

  const [characters, campaigns, movable] = await Promise.all([
    loadCharacters(supabase, userId),
    loadCampaignOptions(supabase),
    loadMovableCharacters(supabase),
  ]);
  const openCampaigns = campaigns.filter((c) => c.allows_signups);
  const names = characters.map((c) => c.name);
  const campaignsById = new Map(campaigns.map((c) => [c.id, c]));

  return (
    <>
      {returnTo && (
        <p role="status" className="return-note">
          Add or reactivate a character for that campaign, and you&apos;ll go straight back
          to the session to sign up. <a href="#add-character">Add a character</a> ·{" "}
          <Link href={returnTo}>Back to the session</Link>
        </p>
      )}
      <section className="profile-section">
        <h2>Your characters</h2>
        {characters.length === 0 ? (
          <p className="muted">No characters yet. Add one below.</p>
        ) : (
          <ul className="character-list">
            {characters.map((c) => (
              <CharacterItem
                key={c.id}
                character={c}
                campaign={c.campaign_id ? (campaignsById.get(c.campaign_id) ?? null) : null}
                openCampaigns={openCampaigns}
                canMove={movable?.has(c.id) ?? false}
                copyName={movable && !c.dm_blocked ? nextCopyName(c.name, names) : null}
                returnTo={returnTo}
              />
            ))}
          </ul>
        )}
        <p className="muted hint">
          Characters can&apos;t be deleted. Deactivate one you no longer play. Only active
          characters can be used to sign up.
        </p>
      </section>

      <section className="profile-section">
        <h2 id="add-character">Add a character</h2>
        <AddCharacterForm
          campaigns={campaigns}
          canBeWithoutCampaign={movable !== null}
          defaultCampaignId={defaultCampaignId}
          returnTo={returnTo}
        />
      </section>
    </>
  );
}

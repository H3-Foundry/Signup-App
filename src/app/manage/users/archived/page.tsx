// People who stopped playing, most recently archived first.
import type { Metadata } from "next";
import { loadRoleRows } from "@/lib/manage/data";
import { ARCHIVE } from "@/lib/messages";
import { banDate } from "../../bans/BansFrame";
import { managerGate } from "../../gate";
import { RestoreForm } from "../ArchiveForms";
import { UsersFrame } from "../UsersFrame";

export const metadata: Metadata = { title: "Archived users · D&D Session Signup" };

export default function ArchivedUsersPage() {
  return (
    <UsersFrame tab="archived">
      <ArchivedContent />
    </UsersFrame>
  );
}

async function ArchivedContent() {
  const gate = await managerGate("/manage/users/archived");
  if (!gate.ok) return gate.node;
  if (gate.manager.role !== "admin") {
    return <p className="muted">Only admins can manage users.</p>;
  }
  const { people, canArchive } = await loadRoleRows(gate.supabase);
  if (!canArchive) return <p className="muted">{ARCHIVE.unavailable}</p>;
  const archived = people
    .flatMap((p) => (p.archived_at ? [{ ...p, archived_at: p.archived_at }] : []))
    .sort((a, b) => b.archived_at.localeCompare(a.archived_at));
  if (archived.length === 0) return <p className="muted">{ARCHIVE.nobody}</p>;
  return (
    <ul className="manage-list role-list">
        {archived.map((p) => (
          <li key={p.id}>
            <strong>{p.display_name}</strong>
            <span className="muted hint">
              {p.discord_username && ` · Discord: ${p.discord_username}`}
              {` · ${ARCHIVE.since(banDate(p.archived_at))}`}
            </span>
            <RestoreForm profileId={p.id} name={p.display_name} />
          </li>
        ))}
    </ul>
  );
}

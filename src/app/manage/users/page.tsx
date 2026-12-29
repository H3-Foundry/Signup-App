// Admin users page: everyone who has signed in and isn't archived, with their
// role (player, DM, admin). Only admins can change roles or archive; the
// database functions set_role() and archive_player() enforce that.
import type { Metadata } from "next";
import { loadRoleRows } from "@/lib/manage/data";
import { ARCHIVE } from "@/lib/messages";
import { RoleForm } from "../RoleForms";
import { managerGate } from "../gate";
import { ArchiveForm } from "./ArchiveForms";
import { UsersFrame } from "./UsersFrame";

export const metadata: Metadata = { title: "Users · D&D Session Signup" };

export default function UsersPage() {
  return (
    <UsersFrame tab="users">
      <RolesContent />
    </UsersFrame>
  );
}

async function RolesContent() {
  const gate = await managerGate("/manage/users");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  if (manager.role !== "admin") {
    return <p className="muted">Only admins can manage users.</p>;
  }

  const { people, canArchive } = await loadRoleRows(supabase);
  return (
    <>
      <p className="muted hint">
        Players sign up for sessions. DMs also run their own campaigns (create them, add
        sessions, write recaps). Admins can do everything, including changing roles. People
        appear here after they first sign in with Discord.
      </p>
      {canArchive && <p className="muted hint">{ARCHIVE.hint}</p>}
      <ul className="manage-list role-list">
        {people
          .filter((p) => !p.archived_at)
          .map((p) => (
            <li key={p.id}>
              <strong>{p.display_name}</strong>
              {p.id === manager.userId && " (you)"}
              {p.discord_username && <span className="muted hint"> · Discord: {p.discord_username}</span>}
              <RoleForm profileId={p.id} name={p.display_name} role={p.role} isSelf={p.id === manager.userId} timeFormat={manager.timeFormat} />
              {canArchive && p.role === "player" && (
                <ArchiveForm profileId={p.id} name={p.display_name} timeFormat={manager.timeFormat} />
              )}
            </li>
          ))}
      </ul>
    </>
  );
}

// Admin roles page: everyone who has signed in, with their role (player, DM,
// admin). Only admins can change roles; the database function set_role()
// enforces that and refuses to remove the last admin.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadRoleRows } from "@/lib/manage/data";
import { RoleForm } from "../RoleForms";
import { managerGate } from "../gate";

export const metadata: Metadata = { title: "Roles · D&D Session Signup" };

export default function RolesPage() {
  return (
    <main className="page">
      <p>
        <Link href="/manage">← Manage campaigns</Link>
      </p>
      <h1>Roles</h1>
      <Suspense fallback={<p className="muted">Loading people…</p>}>
        <RolesContent />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/manage">← Manage campaigns</Link>
      </p>
    </main>
  );
}

async function RolesContent() {
  const gate = await managerGate("/manage/roles");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  if (manager.role !== "admin") {
    return <p className="muted">Only admins can change roles.</p>;
  }

  const people = await loadRoleRows(supabase);
  return (
    <>
      <p className="muted hint">
        Players sign up for sessions. DMs also run their own campaigns (create them, add
        sessions, write recaps). Admins can do everything, including changing roles. People
        appear here after they first sign in with Discord.
      </p>
      <ul className="manage-list role-list">
        {people.map((p) => (
          <li key={p.id}>
            <strong>{p.display_name}</strong>
            {p.id === manager.userId && " (you)"}
            {p.discord_username && <span className="muted hint"> · Discord: {p.discord_username}</span>}
            <RoleForm profileId={p.id} name={p.display_name} role={p.role} isSelf={p.id === manager.userId} />
          </li>
        ))}
      </ul>
    </>
  );
}

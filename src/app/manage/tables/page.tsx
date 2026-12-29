// Admin tables page: each venue's game tables. Only admins can change them;
// the database (RLS) enforces that. A table that a session or campaign uses
// can't be deleted (foreign keys), only renamed.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadVenues } from "@/lib/manage/venues";
import { DeleteTableForm, TableForm } from "../VenueForms";
import { managerGate } from "../gate";
import { PageMain } from "../../PageMain";

export const metadata: Metadata = { title: "Tables · D&D Session Signup" };

export default function TablesPage() {
  return (
    <PageMain>
      <h1>Tables</h1>
      <Suspense fallback={<p className="muted">Loading tables…</p>}>
        <TablesContent />
      </Suspense>
    </PageMain>
  );
}

async function TablesContent() {
  const gate = await managerGate("/manage/tables");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  if (manager.role !== "admin") {
    return <p className="muted">Only admins can change venues and tables.</p>;
  }

  const venues = await loadVenues(supabase);
  if (venues.length === 0) {
    return (
      <p className="muted">
        Tables belong to a venue. <Link href="/manage/venues">Add a venue</Link> first.
      </p>
    );
  }
  return (
    <>
      <p className="muted hint">
        Sessions are held at a table. Lower order numbers are listed first. A table a session or
        campaign uses can be renamed but not deleted.
      </p>
      {venues.map((v) => (
        <section key={v.id} className="profile-section venue-card">
          <h2>{v.name}</h2>
          {v.tables.length === 0 ? (
            <p className="muted hint">No tables yet. Sessions here need at least one.</p>
          ) : (
            <ul className="manage-list">
              {v.tables.map((t) => (
                <li key={t.id}>
                  <TableForm venueId={v.id} table={t} />
                  <DeleteTableForm tableId={t.id} name={t.name} />
                </li>
              ))}
            </ul>
          )}
          <TableForm venueId={v.id} />
        </section>
      ))}
    </>
  );
}

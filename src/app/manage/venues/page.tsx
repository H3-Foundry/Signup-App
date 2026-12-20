// Admin venues page: the places sessions are held and their tables. Only
// admins can change them; the database (RLS) enforces that. A venue or table
// that a session or campaign uses can't be deleted (foreign keys), only renamed.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadVenues } from "@/lib/manage/venues";
import { DeleteTableForm, DeleteVenueForm, TableForm, VenueForm } from "../VenueForms";
import { managerGate } from "../gate";

export const metadata: Metadata = { title: "Venues · D&D Session Signup" };

export default function VenuesPage() {
  return (
    <main className="page">
      <p>
        <Link href="/manage">← Manage campaigns</Link>
      </p>
      <h1>Venues and tables</h1>
      <Suspense fallback={<p className="muted">Loading venues…</p>}>
        <VenuesContent />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/manage">← Manage campaigns</Link>
      </p>
    </main>
  );
}

async function VenuesContent() {
  const gate = await managerGate("/manage/venues");
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;
  if (manager.role !== "admin") {
    return <p className="muted">Only admins can change venues and tables.</p>;
  }

  const venues = await loadVenues(supabase);
  return (
    <>
      <p className="muted hint">
        Sessions are held at a table in a venue. Each venue&apos;s time zone sets how its session
        times are shown. Anything a session or campaign uses can be renamed but not deleted.
      </p>
      {venues.length === 0 && (
        <p className="muted">No venues yet. Add one below, then add its tables.</p>
      )}
      {venues.map((v) => (
        <section key={v.id} className="profile-section venue-card">
          <h2>{v.name}</h2>
          <VenueForm venue={v} />
          <h3>Tables</h3>
          {v.tables.length === 0 ? (
            <p className="muted hint">No tables yet. Sessions need at least one.</p>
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
          {v.tables.length === 0 && !v.has_sessions && (
            <DeleteVenueForm venueId={v.id} name={v.name} />
          )}
        </section>
      ))}
      <section className="profile-section">
        <h2>Add a venue</h2>
        <VenueForm />
      </section>
    </>
  );
}

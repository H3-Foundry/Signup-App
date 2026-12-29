// Admin venues page: the places sessions are held. Only admins can change
// them; the database (RLS) enforces that. Tables are on their own tab. A venue
// that has tables or sessions can't be deleted (foreign keys), only renamed.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadVenues } from "@/lib/manage/venues";
import { DeleteVenueForm, VenueForm } from "../VenueForms";
import { managerGate } from "../gate";
import { PageMain } from "../../PageMain";

export const metadata: Metadata = { title: "Venues · D&D Session Signup" };

export default function VenuesPage() {
  return (
    <PageMain>
      <h1>Venues</h1>
      <Suspense fallback={<p className="muted">Loading venues…</p>}>
        <VenuesContent />
      </Suspense>
    </PageMain>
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
        times are shown. Add tables on the <Link href="/manage/tables">Tables</Link> tab.
      </p>
      {venues.length === 0 && <p className="muted">No venues yet. Add one below.</p>}
      {venues.map((v) => (
        <section key={v.id} className="profile-section venue-card">
          <h2>{v.name}</h2>
          <p className="muted hint">
            {v.tables.length === 0
              ? "No tables yet."
              : `${v.tables.length} table${v.tables.length === 1 ? "" : "s"}: ${v.tables.map((t) => t.name).join(", ")}`}
          </p>
          <VenueForm venue={v} />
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

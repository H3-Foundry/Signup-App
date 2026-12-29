// Create a campaign. Any DM or admin can; the creator becomes its DM.
import type { Metadata } from "next";
import Link from "next/link";
import { Suspense } from "react";
import { loadFormOptions } from "@/lib/manage/data";
import { CampaignForm } from "../../CampaignForm";
import { managerGate } from "../../gate";
import { PageMain } from "../../../PageMain";

export const metadata: Metadata = { title: "New campaign · D&D Session Signup" };

export default function NewCampaignPage() {
  return (
    <PageMain>
      <p>
        <Link href="/manage">← Manage campaigns</Link>
      </p>
      <h1>New campaign</h1>
      <Suspense fallback={<p className="muted">Loading…</p>}>
        <NewCampaignContent />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/manage">← Manage campaigns</Link>
      </p>
    </PageMain>
  );
}

async function NewCampaignContent() {
  const gate = await managerGate("/manage/campaigns/new");
  if (!gate.ok) return gate.node;
  const options = await loadFormOptions(gate.supabase);
  return (
    <>
      <p className="muted hint">You&apos;ll be this campaign&apos;s DM.</p>
      <CampaignForm options={options} />
    </>
  );
}

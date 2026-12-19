// Edit one campaign. Its DMs and admins see the form; other DMs see why not.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import {
  canEditCampaign,
  loadCampaignDetail,
  loadCampaignDms,
  loadFormOptions,
} from "@/lib/manage/data";
import { MANAGE } from "@/lib/messages";
import { CampaignForm } from "../../CampaignForm";
import { managerGate } from "../../gate";

export const metadata: Metadata = { title: "Edit campaign · D&D Session Signup" };

type Props = PageProps<"/manage/campaigns/[id]">;

export default function EditCampaignPage({ params, searchParams }: Props) {
  return (
    <main className="page">
      <p>
        <Link href="/manage">← Manage campaigns</Link>
      </p>
      <Suspense fallback={<p className="muted">Loading campaign…</p>}>
        <EditCampaignContent params={params} searchParams={searchParams} />
      </Suspense>
    </main>
  );
}

async function EditCampaignContent({ params, searchParams }: Props) {
  const { id } = await params;
  const { created } = await searchParams;
  const gate = await managerGate(`/manage/campaigns/${id}`);
  if (!gate.ok) return gate.node;
  const { supabase, manager } = gate;

  const campaign = await loadCampaignDetail(supabase, id);
  if (!campaign) notFound();

  if (!canEditCampaign(manager, campaign.id)) {
    return (
      <>
        <h1>{campaign.name}</h1>
        <p className="muted">{MANAGE.notYours}</p>
      </>
    );
  }

  const [options, dms] = await Promise.all([
    loadFormOptions(supabase),
    loadCampaignDms(supabase, campaign.id),
  ]);

  return (
    <>
      <h1>{campaign.name}</h1>
      {created === "1" && (
        <p role="status" className="return-note">
          Campaign created. You&apos;re its DM.
        </p>
      )}
      <p className="muted">
        DM{dms.length === 1 ? "" : "s"}: {dms.length ? dms.join(", ") : "none"} ·{" "}
        <Link href={`/campaigns/${campaign.id}`}>Public page</Link>
      </p>
      <CampaignForm options={options} campaign={campaign} />
    </>
  );
}

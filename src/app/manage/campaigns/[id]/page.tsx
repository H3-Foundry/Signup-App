// One campaign: its sessions (with "New session") and its settings form.
// Its DMs and admins see both; other DMs see why not.
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import {
  canEditCampaign,
  loadCampaignDetail,
  loadCampaignDms,
  loadFormOptions,
  loadMovableCharacters,
} from "@/lib/manage/data";
import { loadCampaignRegulars } from "@/lib/manage/regulars";
import { loadCampaignSessions } from "@/lib/manage/sessions";
import { CO_DM, MANAGE } from "@/lib/messages";
import { loadCampaignOptions } from "@/lib/profile/data";
import { CampaignForm } from "../../CampaignForm";
import { HandOverForm } from "../../HandOverForm";
import { MoveCharacterForm } from "../../MoveCharacterForm";
import { AddCoDmForm, RemoveCoDmForm } from "../../RoleForms";
import { RegularsList } from "../../RegularsList";
import { SessionList } from "../../SessionList";
import { managerGate } from "../../gate";
import { CreatedNote } from "../../CreatedNote";
import { PageMain } from "../../../PageMain";

export const metadata: Metadata = { title: "Edit campaign · D&D Session Signup" };

type Props = PageProps<"/manage/campaigns/[id]">;

export default function EditCampaignPage({ params, searchParams }: Props) {
  return (
    <PageMain>
      <p>
        <Link href="/manage">← Manage campaigns</Link>
      </p>
      <Suspense fallback={<p className="muted">Loading campaign…</p>}>
        <EditCampaignContent params={params} searchParams={searchParams} />
      </Suspense>
      <p className="bottom-nav">
        <Link href="/manage">← Manage campaigns</Link>
      </p>
    </PageMain>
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

  const [options, dms, sessions, regulars, movable, campaigns] = await Promise.all([
    loadFormOptions(supabase),
    loadCampaignDms(supabase, campaign.id),
    loadCampaignSessions(supabase, campaign.id),
    loadCampaignRegulars(supabase, campaign.id),
    loadMovableCharacters(supabase, campaign.id),
    loadCampaignOptions(supabase),
  ]);

  return (
    <>
      <h1>{campaign.name}</h1>
      {created === "1" && (
        <CreatedNote>
          Campaign created. You&apos;re its DM.
        </CreatedNote>
      )}
      <p className="muted">
        <Link href={`/campaigns/${campaign.id}`}>Public page</Link>
      </p>
      <section className="profile-section">
        <h2>Sessions</h2>
        <p>
          <Link href={`/manage/campaigns/${campaign.id}/sessions/new`} className="btn">
            New session
          </Link>
        </p>
        <SessionList sessions={sessions} now={new Date()} timeFormat={gate.manager.timeFormat} />
      </section>
      <section className="profile-section" aria-labelledby="dms-heading">
        <h2 id="dms-heading">DMs</h2>
        {dms.staff.length === 0 ? (
          <p className="muted">This campaign has no DM yet.</p>
        ) : (
          <ul className="dm-list">
            {dms.staff.map((d) => (
              <li key={d.id}>
                <span>
                  {CO_DM.staffName(d.name, d.role)}
                  {d.id === manager.userId && " (you)"}
                </span>
                <RemoveCoDmForm
                  campaignId={campaign.id}
                  profileId={d.id}
                  label={d.name ?? "this former DM"}
                />
              </li>
            ))}
          </ul>
        )}
        <AddCoDmForm campaignId={campaign.id} candidates={dms.candidates} />
        {manager.role === "admin" && dms.canHandOver && dms.staff.length > 0 && (
          <>
            <h3>Hand over campaign</h3>
            <HandOverForm
              campaignId={campaign.id}
              staff={dms.staff.map((d) => ({
                id: d.id,
                name: d.name ?? "",
                label: CO_DM.staffName(d.name, d.role),
                canTakeOver: d.role !== "player",
              }))}
              others={dms.candidates.map((d) => ({ id: d.id, name: d.display_name }))}
              timeFormat={manager.timeFormat}
            />
          </>
        )}
      </section>
      {regulars && (
        <section className="profile-section">
          <h2>Regulars</h2>
          <RegularsList campaignId={campaign.id} listed={regulars.listed} candidates={regulars.candidates} />
        </section>
      )}
      {movable && (
        <section className="profile-section">
          <h2>Move a character</h2>
          <MoveCharacterForm
            characters={movable}
            campaigns={campaigns.filter((c) => c.allows_signups && c.id !== campaign.id)}
            canRemove={manager.role === "admin"}
          />
        </section>
      )}
      <section className="profile-section">
        <h2>Campaign settings</h2>
        <CampaignForm options={options} campaign={campaign} />
      </section>
    </>
  );
}

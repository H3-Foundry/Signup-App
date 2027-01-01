// The two tabs under Manage, Campaigns: the campaigns, and the games whose
// attendance isn't marked. No tabs on a database that can't list those.
import Link from "next/link";
import type { UnmarkedGame } from "@/lib/manage/attendance";
import { ATTENDANCE } from "@/lib/messages";

export function CampaignTabs({
  tab,
  unmarked,
}: {
  tab: "campaigns" | "attendance";
  unmarked: UnmarkedGame[] | null;
}) {
  if (!unmarked) return null;
  return (
    <ul className="manage-tabs" aria-label="Campaigns">
      <li>
        <Link href="/manage" aria-current={tab === "campaigns" ? "page" : undefined}>
          {ATTENDANCE.campaignsTab}
        </Link>
      </li>
      <li>
        <Link href="/manage/attendance" aria-current={tab === "attendance" ? "page" : undefined}>
          {ATTENDANCE.attendanceTab(unmarked.length)}
        </Link>
      </li>
    </ul>
  );
}

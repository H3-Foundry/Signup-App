// What isn't working, for admins. Checked at the moment the page is opened.
import type { Metadata } from "next";
import { Suspense } from "react";
import { formatOpenTime } from "@/lib/board/format";
import { loadStatus, type AppProblem } from "@/lib/manage/status";
import { STATUS } from "@/lib/messages";
import type { TimeFormat } from "@/lib/time/format-pref";
import { PageMain } from "../../PageMain";
import { managerGate } from "../gate";

export const metadata: Metadata = { title: "Status · D&D Session Signup" };

export default function StatusPage() {
  return (
    <PageMain>
      <h1>Status</h1>
      <Suspense fallback={<p className="muted">Checking…</p>}>
        <StatusContent />
      </Suspense>
    </PageMain>
  );
}

async function StatusContent() {
  const gate = await managerGate("/manage/status");
  if (!gate.ok) return gate.node;
  if (gate.manager.role !== "admin") return <p className="muted">{STATUS.adminsOnly}</p>;
  const status = await loadStatus(gate.supabase);
  if (!status) return <p className="muted">{STATUS.unavailable}</p>;

  const { timeFormat } = gate.manager;
  const now = status.problems.filter((p) => !p.ended_at);
  const over = status.problems.filter((p) => p.ended_at);
  return (
    <>
      {now.length === 0 ? (
        <p>{STATUS.allGood}</p>
      ) : (
        <section className="profile-section">
          <h2>{STATUS.now}</h2>
          <ProblemList problems={now} timeFormat={timeFormat} />
        </section>
      )}
      {over.length > 0 && (
        <section className="profile-section">
          <h2>{STATUS.over}</h2>
          <ProblemList problems={over} timeFormat={timeFormat} />
        </section>
      )}
      {status.unreachable.length > 0 && (
        <section className="profile-section">
          <h2>{STATUS.unreachable}</h2>
          <p className="muted hint">{STATUS.unreachableHint}</p>
          <ul className="manage-list">
            {status.unreachable.map((p) => (
              <li key={p.profile_id}>
                <strong>{p.player_name}</strong>
                <p className="muted hint">
                  {STATUS.reasons[p.reason] ?? p.reason} · {formatOpenTime(p.failed_at, p.timezone, timeFormat)}
                </p>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}

function ProblemList({ problems, timeFormat }: { problems: AppProblem[]; timeFormat: TimeFormat }) {
  const when = (p: AppProblem) => {
    if (!p.since) return STATUS.justNow;
    const start = formatOpenTime(p.since, p.timezone, timeFormat);
    return p.ended_at
      ? STATUS.from(start, formatOpenTime(p.ended_at, p.timezone, timeFormat))
      : STATUS.since(start);
  };
  return (
    <ul className="manage-list">
      {problems.map((p) => (
        <li key={p.key}>
          <strong>{p.label}</strong>
          <p className="muted hint">{when(p)}</p>
          {p.detail && <p className="hint">{p.detail}</p>}
        </li>
      ))}
    </ul>
  );
}

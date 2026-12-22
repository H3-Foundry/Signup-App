// Decides what the signup part of each session card shows. Pure function, no
// database access. It mirrors claim_seat()'s rules only to avoid offering a
// button that would certainly fail; the database still checks everything.
import type { PanelMode } from "@/app/SignupPanel";
import type { BoardSession } from "./data";
import { BOARD_NOTICE } from "@/lib/messages";
import { formatOpenTime } from "./format";
import type { Viewer } from "./viewer";
import { DEFAULT_TIME_FORMAT, type TimeFormat } from "@/lib/time/format-pref";

function overlaps(a: BoardSession, b: BoardSession): boolean {
  // Same '[)' ranges as the database: ending at 21:00 doesn't clash with 21:00.
  return Date.parse(a.starts_at) < Date.parse(b.ends_at) && Date.parse(b.starts_at) < Date.parse(a.ends_at);
}

export function panelFor(
  s: BoardSession,
  all: BoardSession[],
  viewer: Viewer | null,
  now: Date,
  tf: TimeFormat = DEFAULT_TIME_FORMAT,
): PanelMode | null {
  if (s.status === "cancelled") return null;
  const started = now.getTime() >= Date.parse(s.starts_at);

  if (!viewer) return started ? null : { kind: "signed-out" };

  const mine = viewer.signups.get(s.id);
  if (mine) {
    const character = viewer.characters.find((c) => c.id === mine.character_id);
    return {
      kind: "signed-up",
      signupId: mine.id,
      characterName: character?.name ?? "your character",
      canCancel: !started,
    };
  }

  if (started) return { kind: "notice", text: BOARD_NOTICE.started };
  if (viewer.campaignOpen.get(s.campaign_id) === false) {
    return { kind: "notice", text: BOARD_NOTICE.campaignClosed(s.campaign_name) };
  }
  if (s.general_open_at && now.getTime() < Date.parse(s.general_open_at)) {
    return {
      kind: "notice",
      text: BOARD_NOTICE.opensAt(formatOpenTime(s.general_open_at, s.venue_timezone, tf)),
    };
  }
  if (s.seats_left <= 0) return { kind: "notice", text: BOARD_NOTICE.full };

  // A confirmed seat in another (not cancelled) session at the same time.
  // If that seat can still be given up (its session hasn't started), offer a
  // switch instead of a dead end; switch_seat() moves it in one transaction.
  const clash = all.find(
    (o) =>
      o.id !== s.id &&
      o.status !== "cancelled" &&
      viewer.signups.get(o.id)?.status === "confirmed" &&
      overlaps(o, s),
  );
  if (clash && now.getTime() >= Date.parse(clash.starts_at)) {
    return { kind: "notice", text: BOARD_NOTICE.overlap(clash.title) };
  }
  const switchFrom = clash
    ? { signupId: viewer.signups.get(clash.id)!.id, title: clash.title, tableName: clash.table_name }
    : undefined;

  const usable = viewer.characters.filter(
    (c) => c.campaign_id === s.campaign_id && c.active && !c.dm_blocked,
  );
  if (usable.length === 0) {
    return {
      kind: "notice",
      text: BOARD_NOTICE.noCharacter(s.campaign_name),
      // The profile page pre-picks this campaign and, after an add or a
      // reactivation, sends the player straight back to this card.
      profileHref: `/profile?campaign=${s.campaign_id}&from=${s.id}`,
    };
  }
  return {
    kind: "form",
    characters: usable.map((c) => ({ id: c.id, name: c.name })),
    switchFrom,
  };
}

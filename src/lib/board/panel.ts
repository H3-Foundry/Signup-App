// Decides what the signup part of each session card shows. Pure function, no
// database access. It mirrors claim_seat()'s rules only to avoid offering a
// button that would certainly fail; the database still checks everything.
import type { PanelMode, SeatForm } from "@/app/SignupPanel";
import type { BoardSession, RosterEntry } from "./data";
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
  roster: RosterEntry[],
  tf: TimeFormat = DEFAULT_TIME_FORMAT,
): PanelMode | null {
  if (s.status === "cancelled") return viewer ? { kind: "closed" } : null;
  const started = now.getTime() >= Date.parse(s.starts_at);

  if (!viewer) return started ? null : { kind: "signed-out" };

  const mine = viewer.signups.get(s.id);
  if (mine) {
    const characterName =
      viewer.characters.find((c) => c.id === mine.character_id)?.name ?? "your character";
    if (mine.status === "confirmed") {
      return { kind: "signed-up", signupId: mine.id, characterName, canCancel: !started };
    }
    if (started) return { kind: "notice", text: BOARD_NOTICE.started };
    // Waiting. If a seat is held for them, or open to anyone, they can take
    // it from here, under the same rules as any signup.
    const deadline = viewer.offers.get(mine.id);
    const offered = deadline !== undefined && now.getTime() < Date.parse(deadline);
    const open =
      offered || s.seats_left > 0
        ? signupMode({ ...s, seats_left: Math.max(s.seats_left, 1) }, all, viewer, now, tf)
        : null;
    return {
      kind: "waitlisted",
      signupId: mine.id,
      characterName,
      position: roster.find((r) => r.signup_id === mine.id)?.waitlist_position ?? null,
      offerUntil: offered ? formatOpenTime(deadline, s.venue_timezone, tf) : undefined,
      alone: roster.filter((r) => r.status === "waitlist").length === 1,
      offersLive: viewer.offersLive,
      seat: open?.kind === "form" ? { ...open, defaultCharacterId: mine.character_id } : undefined,
      seatNotice: open?.kind === "notice" ? open.text : undefined,
    };
  }

  return signupMode(s, all, viewer, now, tf);
}

// How long until the first of these cards opens for signup, in milliseconds, or
// null if none is waiting for that.
export function msUntilOpening(panels: (PanelMode | null)[], now: Date): number | null {
  const waits = panels.flatMap((p) =>
    p?.kind === "notice" && p.opensAt ? [Date.parse(p.opensAt) - now.getTime()] : [],
  );
  return waits.length > 0 ? Math.min(...waits) : null;
}

// For a player with no confirmed seat here: a form (sign up, switch, or join
// the waitlist when full), or the reason there is none.
function signupMode(
  s: BoardSession,
  all: BoardSession[],
  viewer: Viewer,
  now: Date,
  tf: TimeFormat,
): ({ kind: "form" } & SeatForm) | { kind: "notice"; text: string; profileHref?: string; opensAt?: string } {
  const started = now.getTime() >= Date.parse(s.starts_at);
  if (started) return { kind: "notice", text: BOARD_NOTICE.started };
  if (viewer.campaignOpen.get(s.campaign_id) === false) {
    return { kind: "notice", text: BOARD_NOTICE.campaignClosed(s.campaign_name) };
  }
  // With a priority window, the database says when it opens for this player.
  const opening = viewer.openings.get(s.id);
  const opensAt = opening?.opens_at ?? s.general_open_at;
  if (opensAt && now.getTime() < Date.parse(opensAt)) {
    const when = formatOpenTime(opensAt, s.venue_timezone, tf);
    return {
      kind: "notice",
      opensAt,
      text: !opening || opening.early === "everyone"
        ? BOARD_NOTICE.opensAt(when)
        : opening.early === "regular"
          ? BOARD_NOTICE.opensForRegular(when)
          : BOARD_NOTICE.opensAfterRegulars(when),
    };
  }
  const full = s.seats_left <= 0;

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
  const switchFrom = clash && !full
    ? { signupId: viewer.signups.get(clash.id)!.id, title: clash.title, tableName: clash.table_name }
    : undefined;

  const usable = viewer.characters.filter(
    (c) => c.campaign_id === s.campaign_id && c.active && !c.dm_blocked,
  );
  if (usable.length === 0) {
    return {
      kind: "notice",
      text: full
        ? `${BOARD_NOTICE.full} ${BOARD_NOTICE.noCharacterWait(s.campaign_name)}`
        : BOARD_NOTICE.noCharacter(s.campaign_name),
      // The profile page pre-picks this campaign and, after an add or a
      // reactivation, sends the player straight back to this card.
      profileHref: `/profile?campaign=${s.campaign_id}&from=${s.id}`,
    };
  }
  return {
    kind: "form",
    characters: usable.map((c) => ({ id: c.id, name: c.name })),
    switchFrom,
    // Waiting doesn't touch a seat held at the same time; say so.
    waitlist: full
      ? { keepsSeatIn: clash?.title, seatsHeld: (s.seats_held ?? 0) > 0, offersLive: viewer.offersLive }
      : undefined,
  };
}

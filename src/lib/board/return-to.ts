// Where the profile page may send a player back to after they add or
// reactivate a character: the board, or one session card on it. Only these
// exact shapes are accepted, so a crafted link can't redirect off the site.
import { isUuid } from "@/lib/form-data";

export const isSessionId = isUuid;

// "/#s-<session id>" scrolls to that card (its heading has id "s-<id>").
export function sessionCardPath(sessionId: string): string {
  return `/#s-${sessionId}`;
}

// The page for one session, which Discord messages link to.
export function sessionPagePath(sessionId: string): string {
  return `/sessions/${sessionId}`;
}

export function boardReturnPath(value: unknown): string | null {
  if (value === "/") return "/";
  if (typeof value === "string" && value.startsWith("/#s-") && isSessionId(value.slice(4))) {
    return value;
  }
  return null;
}

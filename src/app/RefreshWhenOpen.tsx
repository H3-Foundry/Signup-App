"use client";

// Loads the page's data again when signup opens for this player, so someone
// waiting on the page gets the signup button without reloading.
import { useRouter } from "next/navigation";
import { useEffect } from "react";

const RETRY_MS = 30_000; // if that load failed, for example without a connection
const MAX_TIMEOUT_MS = 2_147_483_647; // setTimeout fires at once beyond this

export function RefreshWhenOpen({ inMs }: { inMs: number | null }) {
  const router = useRouter();
  useEffect(() => {
    if (inMs === null) return;
    let timer: ReturnType<typeof setTimeout>;
    // Up to 5 seconds late, so that not everyone loads at the same moment.
    let due = Date.now() + inMs + 1_000 + Math.random() * 4_000;
    const check = () => {
      clearTimeout(timer);
      // Phones stop timers in the background. This runs again on return.
      if (document.hidden) return;
      if (Date.now() >= due) {
        due = Date.now() + RETRY_MS;
        router.refresh();
      }
      timer = setTimeout(check, Math.min(due - Date.now(), MAX_TIMEOUT_MS));
    };
    check();
    document.addEventListener("visibilitychange", check);
    return () => {
      clearTimeout(timer);
      document.removeEventListener("visibilitychange", check);
    };
  }, [inMs, router]);
  return null;
}

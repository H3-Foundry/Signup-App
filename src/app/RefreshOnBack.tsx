"use client";

// Following a link loads current data by itself. The browser's back and
// forward buttons show the data from last time, so load it again after those.
// Forms keep the values they started with, so once the data is in, PageMain
// is told to start its contents over.
import { useRouter } from "next/navigation";
import { useEffect, useRef, useTransition } from "react";

export const REFRESHED_EVENT = "app:refreshed-on-back";

export function RefreshOnBack() {
  const router = useRouter();
  const [loading, startLoading] = useTransition();
  const wasLoading = useRef(false);

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout>;
    // The wait lets Next.js switch to the other page first.
    const onBack = () => {
      clearTimeout(timer);
      timer = setTimeout(() => startLoading(() => router.refresh()), 0);
    };
    window.addEventListener("popstate", onBack);
    return () => {
      clearTimeout(timer);
      window.removeEventListener("popstate", onBack);
    };
  }, [router]);

  useEffect(() => {
    if (wasLoading.current && !loading) window.dispatchEvent(new Event(REFRESHED_EVENT));
    wasLoading.current = loading;
  }, [loading]);
  return null;
}

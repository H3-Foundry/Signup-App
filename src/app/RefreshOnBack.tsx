"use client";

// Following a link loads current data by itself. The browser's back and
// forward buttons show the data from last time, so load it again after those.
import { useRouter } from "next/navigation";
import { useEffect } from "react";

export function RefreshOnBack() {
  const router = useRouter();
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout>;
    // The wait lets Next.js switch to the other page first.
    const onBack = () => {
      clearTimeout(timer);
      timer = setTimeout(() => router.refresh(), 0);
    };
    window.addEventListener("popstate", onBack);
    return () => {
      clearTimeout(timer);
      window.removeEventListener("popstate", onBack);
    };
  }, [router]);
  return null;
}

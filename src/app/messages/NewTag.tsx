"use client";

// "New" stays while the reader is on the page, although the message is marked
// read as soon as the page opens. Next.js keeps a page they leave in the
// background and runs its effects again when they return: then it goes.
import { useEffect, useRef, useState } from "react";

export function NewTag({ unread }: { unread: boolean }) {
  const [show, setShow] = useState(unread);
  const latest = useRef(unread);
  useEffect(() => {
    latest.current = unread;
  }, [unread]);
  useEffect(() => {
    return () => {
      if (!latest.current) setShow(false);
    };
  }, []);
  return show ? <span className="tag">New</span> : null;
}

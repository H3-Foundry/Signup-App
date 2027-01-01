// Cancelled sessions go below all the others (owner decision). Each group
// keeps the order it came in.
export function cancelledLast<T extends { status: string }>(sessions: T[]): T[] {
  return [
    ...sessions.filter((s) => s.status !== "cancelled"),
    ...sessions.filter((s) => s.status === "cancelled"),
  ];
}

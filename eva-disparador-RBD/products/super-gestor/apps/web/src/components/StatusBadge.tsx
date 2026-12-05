import { Badge } from "./ui";
import type { StatusLabel } from "../lib/status-labels";

/** Badge com o rótulo em português e o tom vindos de `status-labels`. */
export function StatusBadge({ status }: { status: StatusLabel }) {
  return <Badge tone={status.tone}>{status.label}</Badge>;
}

import { useQuery } from "@tanstack/react-query";
import { StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { checkBlacklisted, BLACKLIST_EVA_FLAG } from "@/lib/eva/blacklist-eva";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";

/** Selo "Na blacklist" da ficha do contato (flag eva.blacklist_eva). Sem número ou sem flag: nada. */
export function BlacklistBadge({ phone }: { phone: unknown }) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const on = hasEvaV11Flag(runtime.data, BLACKLIST_EVA_FLAG);
  const digits = (typeof phone === "string" ? phone : "").replace(/\D/g, "");
  const query = useQuery({
    queryKey: ["eva", "blacklist-check", empresaId, digits],
    queryFn: () => checkBlacklisted(empresaId as string, digits),
    enabled: on && Boolean(empresaId) && digits.length >= 10,
    staleTime: 60_000,
  });
  if (!query.data?.blocked) return null;
  return (
    <span data-testid="blacklist-badge">
      <StatusBadge tone="danger">Na blacklist</StatusBadge>
    </span>
  );
}

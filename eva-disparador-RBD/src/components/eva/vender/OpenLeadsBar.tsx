import { Link, useLocation } from "react-router-dom";
import { X } from "lucide-react";
import { StatusBadge } from "@/components/eva";
import { cn } from "@/lib/utils";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import {
  VENDER_PRODUCT_LABEL,
  venderLeadHref,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";

const PRODUCT_DOT: Record<VenderProductCode, string> = {
  MOBIMEDICAL: "bg-eva-v-product-mobimedical",
  MOBIPEDIDOS: "bg-eva-v-product-mobipedidos",
  FREEMOBI: "bg-eva-v-product-freemobi",
};

export type OpenLeadsBarProps = {
  /** Não lidas por lead (a casca soma o que o Inbox já conhece). Sem o mapa, não mostra contador. */
  unreadByLead?: Readonly<Record<string, number>>;
  className?: string;
};

/**
 * Atendimentos abertos: troca de lead em 1 toque, não lidas e fechar. Pronta para o slot
 * `VenderWorkspaceShell` (docs/vender/DESIGN-V2.md §2.1). Sem pins, não ocupa espaço.
 */
export function OpenLeadsBar({ unreadByLead, className }: OpenLeadsBarProps) {
  const { pins, close } = useOpenLeads();
  const location = useLocation();
  if (pins.length === 0) return null;

  return (
    <nav
      aria-label="Atendimentos abertos"
      className={cn("flex items-center gap-2 overflow-x-auto py-1", className)}
    >
      {pins.map((pin) => {
        const href = venderLeadHref(pin.leadId, "conversa");
        const current = location.pathname.startsWith(`/vender/${encodeURIComponent(pin.leadId)}`);
        const unread = unreadByLead?.[pin.leadId] ?? 0;
        return (
          <div
            key={pin.leadId}
            className={cn(
              "flex min-h-11 shrink-0 items-center rounded-full border bg-eva-v-surface-raised",
              current ? "border-eva-v-action bg-eva-v-action-soft" : "border-eva-v-border",
            )}
          >
            <Link
              to={href}
              aria-current={current ? "page" : undefined}
              className="flex min-h-11 max-w-[11rem] items-center gap-2 rounded-l-full pl-3 pr-2 text-sm font-medium text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
            >
              {pin.productCode ? (
                <span
                  className={cn("size-2 shrink-0 rounded-full", PRODUCT_DOT[pin.productCode])}
                  role="img"
                  aria-label={VENDER_PRODUCT_LABEL[pin.productCode]}
                />
              ) : null}
              <span className="truncate">{pin.name}</span>
              {unread > 0 ? <StatusBadge tone="info">{unread}</StatusBadge> : null}
            </Link>
            <button
              type="button"
              aria-label={`Fechar atendimento de ${pin.name}`}
              className="flex min-h-11 min-w-11 items-center justify-center rounded-r-full text-muted-foreground hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
              onClick={() => close(pin.leadId)}
            >
              <X className="h-4 w-4" aria-hidden="true" />
            </button>
          </div>
        );
      })}
    </nav>
  );
}

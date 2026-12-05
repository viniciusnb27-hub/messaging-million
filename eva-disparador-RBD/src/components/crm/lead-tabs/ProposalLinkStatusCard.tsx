import { useCallback, useEffect, useState } from "react";
import { Copy, Link2 } from "lucide-react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  fetchProposalLinkStatus,
  proposalDeliveryLabel,
  proposalLinkStatusLabel,
  proposalLinkUrl,
  type ProposalLinkStatus,
} from "@/lib/eva/seller-proposal-link";

const TONE_VARIANT = {
  neutral: "outline",
  warning: "secondary",
  success: "default",
  danger: "destructive",
} as const;

function formatDateTime(value: string | null | undefined): string | null {
  if (!value) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? null
    : date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}

/**
 * Status do link da proposta no painel do lead (F50-P): enviada, vista, aceita, paga, vencida,
 * com "Copiar link". Com a flag eva.proposta_profissional desligada não aparece nada.
 */
export function ProposalLinkStatusCard({
  empresaId,
  leadId,
  refreshKey = 0,
}: {
  empresaId: string;
  leadId: string;
  refreshKey?: number;
}) {
  const [status, setStatus] = useState<ProposalLinkStatus | null>(null);
  const [failed, setFailed] = useState(false);

  const load = useCallback(async () => {
    setFailed(false);
    try {
      setStatus(await fetchProposalLinkStatus(empresaId, leadId));
    } catch {
      setFailed(true);
    }
  }, [empresaId, leadId]);

  useEffect(() => {
    void load();
  }, [load, refreshKey]);

  if (failed)
    return (
      <div
        role="status"
        className="flex flex-wrap items-center gap-2 text-sm text-muted-foreground"
      >
        Não foi possível ver o status do link.
        <Button size="sm" variant="ghost" onClick={() => void load()}>
          Tentar novamente
        </Button>
      </div>
    );
  if (!status || !status.enabled || status.status === "NONE") return null;

  const label = proposalLinkStatusLabel(status.status);
  const delivery = proposalDeliveryLabel(status.deliveryStatus);
  const viewed = formatDateTime(status.viewedAt);
  const copy = async () => {
    if (!status.path) return;
    try {
      await navigator.clipboard.writeText(proposalLinkUrl(status.path));
      toast.success("Link copiado. Cole na conversa com o cliente.");
    } catch {
      toast.error("Não foi possível copiar o link.");
    }
  };

  return (
    <div
      className="space-y-2 rounded-md border bg-muted/30 p-3 text-sm"
      aria-label="Link da proposta"
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <span className="flex items-center gap-2 font-medium">
          <Link2 className="h-4 w-4" aria-hidden="true" />
          Link da proposta
          {status.channel === "EVA" ? (
            <span className="text-xs text-muted-foreground">(enviado pela Eva)</span>
          ) : null}
        </span>
        <Badge variant={TONE_VARIANT[label.tone]}>{label.label}</Badge>
      </div>
      {viewed ? (
        <p className="text-xs text-muted-foreground">
          Vista em {viewed}
          {status.viewCount && status.viewCount > 1 ? ` (${status.viewCount} vezes)` : ""}.
        </p>
      ) : null}
      {delivery ? <p className="text-xs text-muted-foreground">{delivery}</p> : null}
      {status.path ? (
        <Button size="sm" variant="outline" onClick={() => void copy()}>
          <Copy className="mr-1 h-4 w-4" aria-hidden="true" />
          Copiar link
        </Button>
      ) : null}
    </div>
  );
}

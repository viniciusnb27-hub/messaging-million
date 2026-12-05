import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { avisoSemConversa, portalProposalLink } from "@/lib/eva/vendedor-nova-venda";

/**
 * Lead criado pelo vendedor que nunca escreveu para o produto no WhatsApp (padrão: MobiMedical): a EVA não manda
 * mensagem para ele (a regra de envio não muda). O vendedor copia o link do portal e manda pelo
 * WhatsApp dele; quando o cliente responder, a EVA assume o resto.
 */
export function SemConversaAviso({ productLabel }: { productLabel?: string } = {}) {
  const copyLink = async () => {
    try {
      await navigator.clipboard.writeText(portalProposalLink());
      toast.success("Link copiado. Mande pelo seu WhatsApp.");
    } catch {
      toast.error("Não foi possível copiar o link. Selecione e copie o endereço do portal.");
    }
  };
  return (
    <div
      role="status"
      aria-label="Cliente ainda não falou no WhatsApp"
      className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-warning p-3 text-sm"
    >
      <p className="max-w-prose">{avisoSemConversa(productLabel)}</p>
      <Button size="sm" variant="outline" onClick={() => void copyLink()}>
        Copiar link
      </Button>
    </div>
  );
}

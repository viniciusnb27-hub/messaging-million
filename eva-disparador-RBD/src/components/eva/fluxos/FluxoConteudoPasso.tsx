import { Bot, ExternalLink } from "lucide-react";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { linkDoAgente, previaDoTexto, useConteudoDoPasso } from "@/lib/eva/fluxos/conteudo-passos";
import { PAPEL_AGENTE_LABEL } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoGraphNode } from "@/lib/eva/fluxos/types";

/**
 * O que o passo manda ou chama, só para ler: prévia do texto da mensagem (o completo aparece ao
 * passar o mouse) e o agente do passo com o modelo e o link para abri-lo.
 */
export function FluxoConteudoPasso({ node }: { node: Pick<FluxoGraphNode, "id" | "type"> }) {
  const conteudo = useConteudoDoPasso(node.id);

  if (node.type === "mensagem" && conteudo?.texto) {
    return (
      <Tooltip>
        <TooltipTrigger asChild>
          <p
            data-testid="fluxo-no-texto"
            className="nodrag mt-1.5 line-clamp-3 whitespace-pre-line rounded-md bg-primary/[0.06] px-2 py-1 text-[0.72rem] leading-4 text-foreground/90"
          >
            {previaDoTexto(conteudo.texto)}
          </p>
        </TooltipTrigger>
        <TooltipContent side="bottom" className="fx-dica max-w-sm whitespace-pre-line text-xs">
          {conteudo.texto}
        </TooltipContent>
      </Tooltip>
    );
  }

  if (node.type === "agente" && conteudo?.eva) {
    const { eva } = conteudo;
    const papel = PAPEL_AGENTE_LABEL[eva.papel] ?? eva.papel;
    const p = eva.previa;
    const hoje =
      !p || p.source === "desligado"
        ? "Públicos desligado"
        : p.agenteNome
          ? `hoje: ${p.agenteNome}${p.publicoNome ? ` (${p.publicoNome})` : ""}`
          : "nenhum agente atende";
    return (
      <p
        data-testid="fluxo-no-agente-eva"
        className="mt-1.5 flex flex-wrap items-center gap-x-1.5 gap-y-0.5 text-[0.72rem] leading-4"
      >
        <Bot className="size-3 shrink-0" aria-hidden />
        <span className="font-medium">EVA escolhe: {papel}</span>
        <span className="opacity-70">· {hoje}</span>
      </p>
    );
  }

  if (node.type === "agente" && conteudo?.agente) {
    const { agente } = conteudo;
    return (
      <p
        data-testid="fluxo-no-agente-info"
        className="mt-1.5 flex flex-wrap items-center gap-x-1.5 gap-y-0.5 text-[0.72rem] leading-4"
      >
        <Bot className="size-3 shrink-0" aria-hidden />
        <a
          href={linkDoAgente(agente.id)}
          target="_blank"
          rel="noreferrer"
          className="nodrag inline-flex items-center gap-1 font-medium text-primary underline-offset-2 hover:underline"
          title="Abrir o agente"
          onClick={(event) => event.stopPropagation()}
        >
          {agente.nome}
          <ExternalLink className="size-3" aria-hidden />
        </a>
        <span className="opacity-70">
          · {agente.modelo ?? "modelo padrão"}
          {agente.ativo ? "" : " · pausado"}
        </span>
      </p>
    );
  }

  return null;
}

import { useState, type DragEvent } from "react";
import { ChevronLeft, ChevronRight, Search } from "lucide-react";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { FLUXO_NODE_CATALOG, FLUXO_PALETTE_ORDER } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoNodeType } from "@/lib/eva/fluxos/types";
import { cn } from "@/lib/utils";

export const FLUXO_DRAG_TYPE = "application/eva-fluxo-node";

function normalizar(texto: string) {
  return texto.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
}

/**
 * Biblioteca de caixas (item 6): busca, arrastar para o canvas ou clicar para colocar no centro.
 * Pode ser recolhida para só os ícones.
 */
export function FluxoPalette({
  onAdicionar,
  className,
}: {
  onAdicionar: (type: FluxoNodeType) => void;
  className?: string;
}) {
  const [busca, setBusca] = useState("");
  const [recolhida, setRecolhida] = useState(false);
  const termo = normalizar(busca.trim());
  const tipos = FLUXO_PALETTE_ORDER.filter((type) => {
    if (!termo) return true;
    const entry = FLUXO_NODE_CATALOG[type];
    return normalizar(`${entry.label} ${entry.descricao}`).includes(termo);
  });

  const onDragStart = (event: DragEvent<HTMLElement>, type: FluxoNodeType) => {
    event.dataTransfer.setData(FLUXO_DRAG_TYPE, type);
    event.dataTransfer.effectAllowed = "move";
  };

  return (
    <aside
      aria-label="Biblioteca de caixas"
      data-testid="fluxo-paleta"
      data-recolhida={recolhida ? "true" : "false"}
      className={cn("fx-paleta", recolhida ? "w-14" : "w-56", className)}
    >
      <div className="flex items-center gap-1">
        {!recolhida ? (
          <label className="fx-paleta__busca">
            <Search className="size-3.5 opacity-60" aria-hidden />
            <input
              value={busca}
              onChange={(event) => setBusca(event.target.value)}
              placeholder="Buscar caixa"
              aria-label="Buscar caixa"
              className="w-full bg-transparent text-xs outline-none"
            />
          </label>
        ) : null}
        <button
          type="button"
          className="fx-paleta__recolher"
          aria-label={recolhida ? "Abrir biblioteca" : "Recolher biblioteca"}
          onClick={() => setRecolhida((v) => !v)}
        >
          {recolhida ? <ChevronRight className="size-4" /> : <ChevronLeft className="size-4" />}
        </button>
      </div>
      <div className="flex flex-col gap-1">
        {tipos.map((type) => {
          const entry = FLUXO_NODE_CATALOG[type];
          const Icon = entry.Icon;
          const botao = (
            <button
              type="button"
              draggable
              aria-label={`Adicionar ${entry.label}`}
              data-testid={`fluxo-paleta-${type}`}
              onDragStart={(event) => onDragStart(event, type)}
              onClick={() => onAdicionar(type)}
              className={cn("fx-paleta__item", recolhida ? "fx-icon" : "fx-paleta__linha")}
              data-tipo={type}
            >
              {recolhida ? (
                <Icon className="size-4" aria-hidden />
              ) : (
                <>
                  <span className="fx-icon fx-icon--sm" data-tipo={type}>
                    <Icon className="size-4" aria-hidden />
                  </span>
                  <span className="min-w-0 text-left">
                    <span className="block text-xs font-semibold">{entry.label}</span>
                    <span className="block truncate text-[0.68rem] opacity-70">
                      {entry.descricao}
                    </span>
                  </span>
                </>
              )}
            </button>
          );
          return recolhida ? (
            <Tooltip key={type}>
              <TooltipTrigger asChild>{botao}</TooltipTrigger>
              <TooltipContent side="right" className="text-xs">
                <p className="font-semibold">{entry.label}</p>
                <p className="opacity-80">{entry.descricao}</p>
              </TooltipContent>
            </Tooltip>
          ) : (
            <div key={type}>{botao}</div>
          );
        })}
        {tipos.length === 0 ? (
          <p className="px-2 py-3 text-xs opacity-70">Nenhuma caixa com esse nome.</p>
        ) : null}
      </div>
    </aside>
  );
}

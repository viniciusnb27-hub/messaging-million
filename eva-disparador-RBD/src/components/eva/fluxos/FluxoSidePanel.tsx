import { useState } from "react";
import * as TabsPrimitive from "@radix-ui/react-tabs";
import { AlertTriangle, Lock, Trash2, Users, Wand2, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { StatusBadge } from "@/components/eva/primitives";
import { getNodeCatalog, regrasDoNo } from "@/lib/eva/fluxos/node-catalog";
import {
  FLOW_REGRAS,
  type FluxoGraphNode,
  type FluxoNodeConfigMap,
  type FluxoResumo,
  type SupervisorProblema,
} from "@/lib/eva/fluxos/types";
import { cn } from "@/lib/utils";
import { getFluxoNodeEditor } from "./node-editors";

export type FluxoSidePanelProps = {
  node: FluxoGraphNode | null;
  flow: FluxoResumo | null;
  readOnly: boolean;
  leads: number | null;
  erro: string | null;
  problemas: SupervisorProblema[];
  onChange: (patch: {
    label?: string;
    config?: Partial<FluxoNodeConfigMap[keyof FluxoNodeConfigMap]>;
  }) => void;
  onRemove: () => void;
  onClose: () => void;
  onAbrirClientes?: (nodeId: string) => void;
  onCorrigir?: (problema: SupervisorProblema) => void;
  corrigindo?: boolean;
  className?: string;
};

const ABA_TRIGGER =
  "inline-flex items-center gap-1.5 rounded-[0.7rem] px-2.5 py-1.5 text-xs font-medium text-muted-foreground transition data-[state=active]:bg-background/86 data-[state=active]:text-foreground";

/**
 * Painel lateral do nó selecionado (item 8): abas Configurar | Mensagem | Regras, com prévia no
 * formato WhatsApp, leads agora (clique abre a lista), problemas do Supervisor com "Corrigir".
 */
export function FluxoSidePanel({
  node,
  flow,
  readOnly,
  leads,
  erro,
  problemas,
  onChange,
  onRemove,
  onClose,
  onAbrirClientes,
  onCorrigir,
  corrigindo,
  className,
}: FluxoSidePanelProps) {
  const [aba, setAba] = useState("configurar");
  if (!node) {
    return (
      <aside
        data-testid="fluxo-painel-vazio"
        className={cn(
          "eva-panel-soft flex flex-col justify-center rounded-[1.5rem] p-5 text-center",
          className,
        )}
      >
        <p className="text-sm font-semibold text-foreground">
          Toque numa caixa para ver os detalhes
        </p>
        <p className="mt-1 text-xs leading-5 text-muted-foreground">
          {readOnly
            ? "No celular você só visualiza. Para editar, abra no computador."
            : 'Arraste uma caixa da biblioteca, ligue os passos pelas bolinhas e ajuste cada um aqui. Dica: o "+" no meio de uma seta insere um passo entre dois.'}
        </p>
      </aside>
    );
  }

  const entry = getNodeCatalog(node.type);
  const Icon = entry.Icon;
  const regras = regrasDoNo(node);
  const Editor = getFluxoNodeEditor(node.type);
  const mensagem =
    node.type === "mensagem" ? (node.config as FluxoNodeConfigMap["mensagem"]) : null;
  const agente = node.type === "agente" ? (node.config as FluxoNodeConfigMap["agente"]) : null;

  return (
    <aside
      data-testid="fluxo-painel"
      aria-label={`Detalhes de ${node.label}`}
      className={cn("eva-panel-soft flex flex-col rounded-[1.5rem]", className)}
    >
      <header className="flex items-start gap-3 border-b border-border/50 p-4">
        <span className="fx-icon" data-tipo={node.type}>
          <Icon className="size-5" aria-hidden />
        </span>
        <div className="min-w-0 flex-1">
          <p className="text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-muted-foreground">
            {entry.label}
          </p>
          <h3 className="truncate text-base font-semibold text-foreground">{node.label}</h3>
        </div>
        <Button variant="ghost" size="icon" aria-label="Fechar painel" onClick={onClose}>
          <X className="size-4" />
        </Button>
      </header>

      <div className="flex-1 space-y-4 overflow-y-auto p-4">
        {erro ? (
          <p className="rounded-xl border border-destructive/40 bg-destructive/10 px-3 py-2 text-xs text-foreground">
            {erro}
          </p>
        ) : null}

        <div className="grid grid-cols-2 gap-3">
          <button
            type="button"
            className="eva-chip-surface rounded-xl p-3 text-left transition hover:bg-primary/[0.06]"
            onClick={() => onAbrirClientes?.(node.id)}
            aria-label="Ver quem está neste passo"
          >
            <p className="flex items-center gap-1 text-[0.65rem] font-semibold uppercase tracking-[0.14em] text-muted-foreground">
              <Users className="size-3" aria-hidden /> Agora
            </p>
            <p className="mt-1 text-xl font-semibold tabular-nums text-foreground">
              {leads ?? "–"}
            </p>
            <p className="text-xs text-muted-foreground">
              {leads === 1 ? "pessoa neste passo" : "pessoas neste passo"}
            </p>
          </button>
          <div
            className={cn(
              "eva-chip-surface rounded-xl p-3",
              problemas.length && "border border-warning/40",
            )}
          >
            <p className="flex items-center gap-1 text-[0.65rem] font-semibold uppercase tracking-[0.14em] text-muted-foreground">
              <AlertTriangle className="size-3" aria-hidden /> Supervisor
            </p>
            <p className="mt-1 text-xl font-semibold tabular-nums text-foreground">
              {problemas.length}
            </p>
            <p className="text-xs text-muted-foreground">
              {problemas.length === 1 ? "problema aberto" : "problemas abertos"}
            </p>
          </div>
        </div>

        {problemas.length ? (
          <section aria-label="Problemas do Supervisor" className="space-y-2">
            {problemas.map((p) => (
              <div
                key={p.id}
                className="rounded-xl border border-warning/40 bg-warning/5 p-3 text-xs leading-5"
              >
                <p className="font-semibold text-foreground">{p.lead_ref}</p>
                <p className="text-muted-foreground">{p.descricao}</p>
                {p.sugestao ? (
                  <div className="mt-2 flex items-center justify-between gap-2">
                    <p className="text-foreground">Sugestão: {p.sugestao}</p>
                    {onCorrigir ? (
                      <Button
                        size="sm"
                        variant="outline"
                        disabled={corrigindo}
                        onClick={() => onCorrigir(p)}
                      >
                        <Wand2 className="size-3.5" /> Corrigir
                      </Button>
                    ) : null}
                  </div>
                ) : null}
              </div>
            ))}
          </section>
        ) : null}

        <TabsPrimitive.Root value={aba} onValueChange={setAba}>
          <TabsPrimitive.List
            aria-label="Partes do passo"
            className="eva-chip-surface inline-flex h-auto flex-wrap gap-1 rounded-[0.9rem] p-1"
          >
            <TabsPrimitive.Trigger value="configurar" className={ABA_TRIGGER}>
              Configurar
            </TabsPrimitive.Trigger>
            <TabsPrimitive.Trigger value="mensagem" className={ABA_TRIGGER}>
              Mensagem
            </TabsPrimitive.Trigger>
            <TabsPrimitive.Trigger value="regras" className={ABA_TRIGGER}>
              <Lock className="size-3" aria-hidden /> Regras
              {regras.length ? <span className="opacity-70">{regras.length}</span> : null}
            </TabsPrimitive.Trigger>
          </TabsPrimitive.List>

          <TabsPrimitive.Content value="configurar" className="mt-3 space-y-3 outline-none">
            {flow?.kind === "SISTEMA" ? (
              <StatusBadge tone="info">Grava na configuração real</StatusBadge>
            ) : null}
            <Editor node={node} flow={flow} readOnly={readOnly} onChange={onChange as never} />
          </TabsPrimitive.Content>

          <TabsPrimitive.Content value="mensagem" className="mt-3 outline-none">
            {mensagem || agente ? (
              <div className="space-y-2">
                <p className="text-xs text-muted-foreground">
                  {mensagem
                    ? `Como chega no ${mensagem.canal === "email" ? "e-mail" : "WhatsApp"}${mensagem.voz ? ", com áudio" : ""}:`
                    : "O agente conversa livremente; este é o objetivo que ele segue:"}
                </p>
                <div className="fx-wa" data-testid="fluxo-previa-whatsapp">
                  <div className="fx-wa__bolha">
                    {mensagem
                      ? mensagem.texto?.trim() ||
                        (mensagem.template_key
                          ? `[modelo "${mensagem.template_key}"]`
                          : "Escreva o texto na aba Configurar.")
                      : agente?.objetivo || "Defina o objetivo na aba Configurar."}
                    <span className="fx-wa__hora">09:12</span>
                  </div>
                </div>
              </div>
            ) : (
              <p className="text-xs text-muted-foreground">Este passo não envia mensagem.</p>
            )}
          </TabsPrimitive.Content>

          <TabsPrimitive.Content value="regras" className="mt-3 outline-none">
            {regras.length ? (
              <ul className="space-y-2" aria-label="Regras que valem neste passo">
                {regras.map((key) => (
                  <li
                    key={key}
                    className="rounded-xl border border-border/50 p-3 text-xs leading-5"
                  >
                    <p className="flex items-center gap-1.5 font-semibold text-foreground">
                      <Lock className="size-3 text-success" aria-hidden /> {FLOW_REGRAS[key].titulo}
                    </p>
                    <p className="text-muted-foreground">{FLOW_REGRAS[key].explicacao}</p>
                  </li>
                ))}
              </ul>
            ) : (
              <p className="text-xs text-muted-foreground">
                Nenhuma regra específica vale neste passo.
              </p>
            )}
          </TabsPrimitive.Content>
        </TabsPrimitive.Root>
      </div>

      {!readOnly ? (
        <footer className="border-t border-border/50 p-3">
          <Button
            variant="ghost"
            className="w-full justify-center text-destructive hover:text-destructive"
            onClick={onRemove}
          >
            <Trash2 className="size-4" /> Remover passo
          </Button>
        </footer>
      ) : null}
    </aside>
  );
}

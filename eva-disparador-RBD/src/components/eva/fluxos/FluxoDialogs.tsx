import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { AlertTriangle, CheckCircle2, Keyboard, Play, Wand2, Zap } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { Switch } from "@/components/ui/switch";
import { StatusBadge } from "@/components/eva/primitives";
import { ClientStatusBadge } from "@/components/eva/ds/ClientStatusBadge";
import { getNodeCatalog, resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import { compararGraphs } from "@/lib/eva/fluxos/layout";
import { LEAD_FICTICIO_PADRAO, tempoPrevisto } from "@/lib/eva/fluxos/simulador-local";
import type {
  FluxoClienteNoNo,
  FluxoLeadFicticio,
  FluxoSimulacaoPasso,
  FluxoVersao,
  SupervisorProblema,
} from "@/lib/eva/fluxos/types";
import { cn } from "@/lib/utils";

const dataHora = (iso: string) =>
  new Date(iso).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });

/* ---------------------------------------------------------------- Novo Flow */
export function NovoFluxoDialog({
  open,
  onOpenChange,
  onCriar,
  pendente,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onCriar: (name: string, productKey: string | null) => void;
  pendente: boolean;
}) {
  const [name, setName] = useState("");
  const [product, setProduct] = useState("mobimedical");
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>Novo Flow</DialogTitle>
          <DialogDescription>
            Nasce como rascunho, com um gatilho. Nada acontece até você publicar.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-1.5">
            <Label htmlFor="novo-flow-nome">Nome</Label>
            <Input
              id="novo-flow-nome"
              value={name}
              placeholder="Ex.: Reativação de cancelados"
              onChange={(event) => setName(event.target.value)}
              autoFocus
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="novo-flow-produto">Produto</Label>
            <Input
              id="novo-flow-produto"
              value={product}
              onChange={(event) => setProduct(event.target.value)}
            />
          </div>
        </div>
        <DialogFooter>
          <Button variant="ghost" onClick={() => onOpenChange(false)}>
            Cancelar
          </Button>
          <Button
            disabled={!name.trim() || pendente}
            onClick={() => onCriar(name.trim(), product.trim() || null)}
          >
            Criar Flow
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

/* ------------------------------------------------------------------ Simular */
/**
 * Item 12: a simulação lista os passos com o tempo previsto e, no canvas, a bolinha anda passo a
 * passo (o pai recebe `onPassoAtivo`).
 */
export function SimularDialog({
  open,
  onOpenChange,
  onSimular,
  passos,
  pendente,
  onPassoAtivo,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onSimular: (lead: FluxoLeadFicticio) => void;
  passos: FluxoSimulacaoPasso[] | null;
  pendente: boolean;
  onPassoAtivo: (nodeId: string | null) => void;
}) {
  const [lead, setLead] = useState<FluxoLeadFicticio>(LEAD_FICTICIO_PADRAO);
  const [indice, setIndice] = useState(-1);
  const set = (patch: Partial<FluxoLeadFicticio>) => setLead((atual) => ({ ...atual, ...patch }));

  // A bolinha anda sozinha, um passo a cada 700 ms, e para no fim.
  useEffect(() => {
    if (!passos?.length) {
      setIndice(-1);
      onPassoAtivo(null);
      return;
    }
    setIndice(0);
    let i = 0;
    onPassoAtivo(passos[0].node_id);
    const id = window.setInterval(() => {
      i += 1;
      if (i >= passos.length) {
        window.clearInterval(id);
        return;
      }
      setIndice(i);
      onPassoAtivo(passos[i].node_id);
    }, 700);
    return () => window.clearInterval(id);
  }, [passos, onPassoAtivo]);

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>Simular com um cliente de teste</DialogTitle>
          <DialogDescription>
            Mostra o caminho que esta pessoa faria e quando cada passo aconteceria. Nenhuma
            mensagem, cobrança ou ligação é feita.
          </DialogDescription>
        </DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          <div className="space-y-1.5">
            <Label htmlFor="sim-nome">Nome</Label>
            <Input
              id="sim-nome"
              value={lead.nome}
              onChange={(e) => set({ nome: e.target.value })}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="sim-status">Status do cliente</Label>
            <Input
              id="sim-status"
              value={lead.status_cliente}
              onChange={(e) => set({ status_cliente: e.target.value })}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="sim-produto">Produto</Label>
            <Input
              id="sim-produto"
              value={lead.produto}
              onChange={(e) => set({ produto: e.target.value })}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="sim-vidas">Vidas</Label>
            <Input
              id="sim-vidas"
              type="number"
              min={1}
              value={lead.vidas}
              onChange={(e) => set({ vidas: Number(e.target.value) || 1 })}
            />
          </div>
          <div className="flex items-center justify-between rounded-xl border border-border/60 px-3 py-2">
            <Label htmlFor="sim-respondeu">Respondeu</Label>
            <Switch
              id="sim-respondeu"
              checked={lead.respondeu}
              onCheckedChange={(v) => set({ respondeu: v })}
            />
          </div>
          <div className="flex items-center justify-between rounded-xl border border-border/60 px-3 py-2">
            <Label htmlFor="sim-pagou">Pagou</Label>
            <Switch
              id="sim-pagou"
              checked={lead.pagou}
              onCheckedChange={(v) => set({ pagou: v })}
            />
          </div>
        </div>
        <Button className="w-full sm:w-auto" disabled={pendente} onClick={() => onSimular(lead)}>
          <Play className="size-4" /> Rodar simulação
        </Button>

        {passos ? (
          <ol data-testid="simulacao-passos" className="space-y-2">
            {passos.length === 0 ? (
              <li className="text-sm text-muted-foreground">
                O Flow não tem gatilho, então nada aconteceria.
              </li>
            ) : null}
            {passos.map((passo, i) => {
              const entry = getNodeCatalog(passo.type);
              const Icon = entry.Icon;
              return (
                <li
                  key={`${passo.ordem}-${passo.node_id}`}
                  data-ativo={i === indice ? "true" : "false"}
                  className={cn(
                    "flex items-start gap-3 rounded-xl border border-border/50 p-3 transition",
                    i === indice && "border-primary/60 bg-primary/[0.06]",
                    i > indice && "opacity-50",
                  )}
                >
                  <span className="fx-icon fx-icon--sm" data-tipo={passo.type}>
                    <Icon className="size-4" aria-hidden />
                  </span>
                  <div className="min-w-0 flex-1">
                    <p className="text-sm font-semibold text-foreground">
                      {passo.ordem}. {passo.label}
                      <span className="ml-2 text-xs font-medium text-muted-foreground">
                        {tempoPrevisto(passo.horas_acumuladas)}
                      </span>
                    </p>
                    <p className="text-xs leading-5 text-muted-foreground">{passo.descricao}</p>
                  </div>
                  {passo.efeito_externo ? (
                    <StatusBadge tone="warning" icon={<Zap className="size-3" />}>
                      Efeito externo
                    </StatusBadge>
                  ) : null}
                </li>
              );
            })}
          </ol>
        ) : null}
      </DialogContent>
    </Dialog>
  );
}

/* ------------------------------------------------------------------ Versões */
/** Item 15: lista, compara duas versões (o que mudou) e volta com 1 clique. */
export function VersoesSheet({
  open,
  onOpenChange,
  versoes,
  versaoAtualId,
  versaoAbertaId,
  readOnly,
  onAbrir,
  onPublicar,
  pendente,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  versoes: FluxoVersao[];
  versaoAtualId: string | null;
  versaoAbertaId: string | null;
  readOnly: boolean;
  onAbrir: (versao: FluxoVersao) => void;
  onPublicar: (versao: FluxoVersao) => void;
  pendente: boolean;
}) {
  const [comparar, setComparar] = useState<string[]>([]);
  const diff = useMemo(() => {
    if (comparar.length !== 2) return null;
    const [a, b] = comparar
      .map((id) => versoes.find((v) => v.id === id))
      .filter((v): v is FluxoVersao => Boolean(v))
      .sort((x, y) => x.version - y.version);
    if (!a || !b) return null;
    return { a, b, diff: compararGraphs(a.graph, b.graph) };
  }, [comparar, versoes]);

  const alternar = (id: string) =>
    setComparar((atual) =>
      atual.includes(id) ? atual.filter((x) => x !== id) : [...atual.slice(-1), id],
    );

  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent side="right" className="w-full overflow-y-auto sm:max-w-md">
        <SheetHeader>
          <SheetTitle>Versões</SheetTitle>
          <SheetDescription>
            Cada salvamento vira uma versão. Marque duas para comparar; "Voltar para esta" publica a
            versão escolhida.
          </SheetDescription>
        </SheetHeader>

        {diff ? (
          <section
            data-testid="fluxo-versoes-diff"
            className="mt-4 rounded-xl border border-primary/40 bg-primary/[0.04] p-3 text-xs leading-5"
          >
            <p className="font-semibold text-foreground">
              Da versão {diff.a.version} para a {diff.b.version}
            </p>
            {diff.diff.nos_adicionados.length +
              diff.diff.nos_removidos.length +
              diff.diff.nos_alterados.length +
              diff.diff.ligacoes_adicionadas.length +
              diff.diff.ligacoes_removidas.length ===
            0 ? (
              <p className="text-muted-foreground">Nada mudou entre as duas.</p>
            ) : null}
            {diff.diff.nos_adicionados.map((n) => (
              <p key={`a-${n.id}`} className="text-success">
                + Caixa "{n.label}" ({getNodeCatalog(n.type).label})
              </p>
            ))}
            {diff.diff.nos_removidos.map((n) => (
              <p key={`r-${n.id}`} className="text-destructive">
                − Caixa "{n.label}"
              </p>
            ))}
            {diff.diff.nos_alterados.map(({ antes, depois }) => (
              <p key={`m-${depois.id}`} className="text-foreground">
                ~ "{antes.label}": {resumoDoNo(antes)} → {resumoDoNo(depois)}
                {antes.label !== depois.label ? ` (agora "${depois.label}")` : ""}
              </p>
            ))}
            {diff.diff.ligacoes_adicionadas.length ? (
              <p className="text-success">
                + {diff.diff.ligacoes_adicionadas.length}{" "}
                {diff.diff.ligacoes_adicionadas.length === 1 ? "seta nova" : "setas novas"}
              </p>
            ) : null}
            {diff.diff.ligacoes_removidas.length ? (
              <p className="text-destructive">
                − {diff.diff.ligacoes_removidas.length}{" "}
                {diff.diff.ligacoes_removidas.length === 1 ? "seta removida" : "setas removidas"}
              </p>
            ) : null}
          </section>
        ) : null}

        <ul data-testid="fluxo-versoes" className="mt-4 space-y-2">
          {versoes.length === 0 ? (
            <li className="text-sm text-muted-foreground">Ainda não há versão salva.</li>
          ) : null}
          {versoes.map((versao) => {
            const publicada = versao.id === versaoAtualId;
            const aberta = versao.id === versaoAbertaId;
            return (
              <li
                key={versao.id}
                className={cn(
                  "rounded-xl border border-border/50 p-3",
                  aberta && "border-primary/50 bg-primary/[0.04]",
                )}
              >
                <div className="flex items-center justify-between gap-2">
                  <label className="flex items-center gap-2 text-sm font-semibold text-foreground">
                    <input
                      type="checkbox"
                      className="size-3.5 accent-primary"
                      aria-label={`Comparar versão ${versao.version}`}
                      checked={comparar.includes(versao.id)}
                      onChange={() => alternar(versao.id)}
                    />
                    Versão {versao.version}
                  </label>
                  <div className="flex gap-1.5">
                    {publicada ? <StatusBadge tone="success">Publicada</StatusBadge> : null}
                    {aberta ? <StatusBadge tone="info">Aberta</StatusBadge> : null}
                  </div>
                </div>
                <p className="mt-1 text-xs text-muted-foreground">
                  {dataHora(versao.created_at)}
                  {versao.note ? ` · ${versao.note}` : ""}
                </p>
                <div className="mt-2 flex gap-2">
                  <Button size="sm" variant="outline" onClick={() => onAbrir(versao)}>
                    Abrir
                  </Button>
                  {!readOnly && !publicada ? (
                    <Button size="sm" disabled={pendente} onClick={() => onPublicar(versao)}>
                      Voltar para esta
                    </Button>
                  ) : null}
                </div>
              </li>
            );
          })}
        </ul>
      </SheetContent>
    </Sheet>
  );
}

/* ---------------------------------------------------------------- Supervisor */
const SEVERIDADE_TONE = { alta: "danger", media: "warning", baixa: "info" } as const;
const SEVERIDADE_LABEL = { alta: "Alta", media: "Média", baixa: "Baixa" } as const;

export function ProblemasSheet({
  open,
  onOpenChange,
  problemas,
  nomeDoNo,
  onIrParaNo,
  onCorrigir,
  corrigindo,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  problemas: SupervisorProblema[];
  nomeDoNo: (flowId: string | null, nodeId: string | null) => string | null;
  onIrParaNo: (flowId: string | null, nodeId: string | null) => void;
  onCorrigir?: (problema: SupervisorProblema) => void;
  corrigindo?: boolean;
}) {
  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent side="right" className="w-full overflow-y-auto sm:max-w-md">
        <SheetHeader>
          <SheetTitle>Precisa de atenção</SheetTitle>
          <SheetDescription>
            O Agente Supervisor confere o Flow de hora em hora e aponta quem está no lugar errado.
          </SheetDescription>
        </SheetHeader>
        <ul data-testid="supervisor-problemas" className="mt-5 space-y-2">
          {problemas.length === 0 ? (
            <li className="flex items-center gap-2 rounded-xl border border-success/40 bg-success/5 p-3 text-sm">
              <CheckCircle2 className="size-4 text-success" aria-hidden /> Nenhum problema aberto.
            </li>
          ) : null}
          {problemas.map((p) => {
            const no = nomeDoNo(p.flow_id, p.node_id);
            return (
              <li key={p.id} className="rounded-xl border border-border/50 p-3">
                <div className="flex items-start justify-between gap-2">
                  <p className="flex items-center gap-1.5 text-sm font-semibold text-foreground">
                    <AlertTriangle className="size-4 text-warning" aria-hidden /> {p.lead_ref}
                  </p>
                  <StatusBadge tone={SEVERIDADE_TONE[p.severidade]}>
                    {SEVERIDADE_LABEL[p.severidade]}
                  </StatusBadge>
                </div>
                <p className="mt-1 text-xs leading-5 text-muted-foreground">{p.descricao}</p>
                {p.sugestao ? (
                  <p className="mt-1 text-xs text-foreground">Sugestão: {p.sugestao}</p>
                ) : null}
                <div className="mt-2 flex flex-wrap items-center justify-between gap-2 text-xs text-muted-foreground">
                  <span>{dataHora(p.created_at)}</span>
                  <span className="flex gap-2">
                    {no ? (
                      <Button
                        size="sm"
                        variant="outline"
                        onClick={() => onIrParaNo(p.flow_id, p.node_id)}
                      >
                        Ver no Flow
                      </Button>
                    ) : null}
                    {p.sugestao && onCorrigir ? (
                      <Button size="sm" disabled={corrigindo} onClick={() => onCorrigir(p)}>
                        <Wand2 className="size-3.5" /> Corrigir
                      </Button>
                    ) : null}
                  </span>
                </div>
              </li>
            );
          })}
        </ul>
      </SheetContent>
    </Sheet>
  );
}

/* --------------------------------------------------------- Clientes no passo */
/** Item 19: quem está neste passo agora, com acesso à ficha. */
export function ClientesNoNoSheet({
  open,
  onOpenChange,
  titulo,
  clientes,
  carregando,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  titulo: string;
  clientes: FluxoClienteNoNo[];
  carregando: boolean;
}) {
  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent side="right" className="w-full overflow-y-auto sm:max-w-md">
        <SheetHeader>
          <SheetTitle>Quem está em "{titulo}"</SheetTitle>
          <SheetDescription>Pessoas neste passo agora. Toque para abrir a ficha.</SheetDescription>
        </SheetHeader>
        <ul data-testid="fluxo-clientes-no-no" className="mt-5 space-y-2">
          {carregando ? <li className="text-sm text-muted-foreground">Carregando…</li> : null}
          {!carregando && clientes.length === 0 ? (
            <li className="text-sm text-muted-foreground">Ninguém neste passo agora.</li>
          ) : null}
          {clientes.map((c) => {
            const conteudo = (
              <>
                <div className="flex items-center justify-between gap-2">
                  <p className="text-sm font-semibold text-foreground">{c.nome}</p>
                  {c.status_cliente ? <ClientStatusBadge status={c.status_cliente} /> : null}
                </div>
                <p className="mt-1 text-xs text-muted-foreground">Desde {dataHora(c.desde)}</p>
              </>
            );
            return (
              <li key={c.id}>
                {c.ficha_href ? (
                  <Link
                    to={c.ficha_href}
                    className="block rounded-xl border border-border/50 p-3 transition hover:border-primary/40"
                  >
                    {conteudo}
                  </Link>
                ) : (
                  <div className="rounded-xl border border-border/50 p-3">{conteudo}</div>
                )}
              </li>
            );
          })}
        </ul>
      </SheetContent>
    </Sheet>
  );
}

/* ------------------------------------------------------------------ Atalhos */
const ATALHOS: [string, string][] = [
  ["Arrastar da biblioteca", "Adiciona uma caixa onde soltar"],
  ["Clique na biblioteca", "Adiciona a caixa no centro"],
  ["Arrastar pela bolinha", "Liga duas caixas (sim/não na condição)"],
  ["+ no meio da seta", "Insere um passo entre dois"],
  ["Clique duplo ou Enter", "Abre o editor completo do passo"],
  ["Setas do teclado", "Vão de um passo para o vizinho"],
  ["Delete / Backspace", "Remove o passo selecionado (pede confirmação) ou a seta"],
  ["Shift + arrastar", "Seleciona várias caixas"],
  ["Ctrl + clique", "Soma à seleção"],
  ["Ctrl + C / Ctrl + V", "Copia e cola as caixas selecionadas"],
  ["Ctrl + D", "Duplica a seleção"],
  ["Ctrl + Z / Ctrl + Y", "Desfaz e refaz"],
  ["Roda do mouse", "Rola; Ctrl + roda (ou pinça) dá zoom"],
  ["Arrastar o fundo", "Move o quadro"],
  ["Ajustar à tela / Focar no passo", "Botões no canto de baixo do quadro"],
];

export function AtalhosDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <Keyboard className="size-4" aria-hidden /> Atalhos do editor
          </DialogTitle>
          <DialogDescription>Como mexer no Flow mais rápido.</DialogDescription>
        </DialogHeader>
        <dl
          data-testid="fluxo-atalhos"
          className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-2 text-sm"
        >
          {ATALHOS.map(([tecla, faz]) => (
            <div key={tecla} className="contents">
              <dt className="eva-chip-surface rounded-md px-2 py-0.5 text-xs font-semibold">
                {tecla}
              </dt>
              <dd className="text-muted-foreground">{faz}</dd>
            </div>
          ))}
        </dl>
      </DialogContent>
    </Dialog>
  );
}

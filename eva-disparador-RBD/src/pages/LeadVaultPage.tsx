import { useEffect, useMemo, useRef, useState } from "react";
import {
  Bot,
  Building2,
  CheckCircle2,
  Database,
  MessageCircleMore,
  Search,
  ShieldCheck,
  Sparkles,
  Store,
  Target,
  UsersRound,
  WandSparkles,
} from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  GlassCard,
  MetricCard,
  PageHeader,
  SectionTabs,
  StatusBadge,
  SurfaceHint,
} from "@/components/eva";
import { LEAD_VAULT_PRESETS, mockLeadDataClient } from "@/lib/eva/lead-vault/mock-client";
import { resolveLeadDataClient } from "@/lib/eva/lead-vault/client-factory";
import { createSameOriginLeadDataTransport } from "@/lib/eva/lead-vault/same-origin-transport";
import {
  DEFAULT_LEAD_VAULT_FILTERS,
  type LeadVaultBreakdownRow,
  type LeadDataClient,
  type LeadVaultFilters,
  type LeadVaultOverview,
  type LeadVaultSampleRow,
  type LeadVaultSegmentResult,
} from "@/lib/eva/lead-vault/types";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useAuthStore } from "@/stores/authStore";

const number = new Intl.NumberFormat("pt-BR");

function BreakdownTable({ rows }: { rows: LeadVaultBreakdownRow[] }) {
  return (
    <div className="min-w-0 overflow-x-auto rounded-2xl border border-border/70">
      <table className="w-full min-w-[760px] text-sm">
        <thead className="bg-muted/35 text-left text-xs uppercase tracking-[0.14em] text-muted-foreground">
          <tr>
            <th className="px-4 py-3">Grupo</th>
            <th className="px-4 py-3 text-right">Total</th>
            <th className="px-4 py-3 text-right">MEI</th>
            <th className="px-4 py-3 text-right">iFood</th>
            <th className="px-4 py-3 text-right">WhatsApp válido</th>
            <th className="px-4 py-3 text-right">Elegíveis</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row.key} className="border-t border-border/60">
              <td className="px-4 py-3 font-medium text-foreground">{row.label}</td>
              <td className="px-4 py-3 text-right">{number.format(row.total)}</td>
              <td className="px-4 py-3 text-right">{number.format(row.mei)}</td>
              <td className="px-4 py-3 text-right">{number.format(row.ifood)}</td>
              <td className="px-4 py-3 text-right">{number.format(row.whatsappValid)}</td>
              <td className="px-4 py-3 text-right font-semibold">{number.format(row.eligible)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function SampleTable({ rows }: { rows: LeadVaultSampleRow[] }) {
  const [page, setPage] = useState(0);
  const pageSize = 10;
  const pages = Math.max(1, Math.ceil(rows.length / pageSize));
  const currentPage = Math.min(page, pages - 1);
  useEffect(() => setPage(0), [rows]);
  return (
    <div className="min-w-0 overflow-x-auto rounded-2xl border border-border/70">
      <div className="flex flex-wrap items-center justify-between gap-3 p-4">
        <p role="status" className="text-sm text-muted-foreground">
          Amostra carregada: {rows.length} registros · Página {currentPage + 1} de {pages}. A
          paginação percorre somente esta amostra, não a base completa.
        </p>
        <div className="flex gap-2">
          <Button
            variant="outline"
            disabled={currentPage === 0}
            onClick={() => setPage(currentPage - 1)}
          >
            Página anterior
          </Button>
          <Button
            variant="outline"
            disabled={currentPage + 1 >= pages}
            onClick={() => setPage(currentPage + 1)}
          >
            Próxima página
          </Button>
        </div>
      </div>
      <table className="w-full min-w-[940px] text-sm">
        <thead className="bg-muted/35 text-left text-xs uppercase tracking-[0.14em] text-muted-foreground">
          <tr>
            <th className="px-4 py-3">Empresa</th>
            <th className="px-4 py-3">CNPJ</th>
            <th className="px-4 py-3">Local</th>
            <th className="px-4 py-3">Mercado</th>
            <th className="px-4 py-3">MEI</th>
            <th className="px-4 py-3">iFood</th>
            <th className="px-4 py-3">Telefone</th>
            <th className="px-4 py-3">Fit</th>
          </tr>
        </thead>
        <tbody>
          {rows.slice(currentPage * pageSize, (currentPage + 1) * pageSize).map((row) => (
            <tr key={row.id} className="border-t border-border/60">
              <td className="px-4 py-3">
                <div className="font-medium text-foreground">{row.displayName}</div>
                <div className="text-xs text-muted-foreground">{row.evidenceClass}</div>
              </td>
              <td className="px-4 py-3">{row.cnpj}</td>
              <td className="px-4 py-3">
                {row.city} / {row.uf}
              </td>
              <td className="px-4 py-3">
                {row.market}
                <div className="text-xs text-muted-foreground">{row.cnae}</div>
              </td>
              <td className="px-4 py-3">{row.mei ? "Sim" : "Não"}</td>
              <td className="px-4 py-3">{row.ifood ? "Sim" : "Não"}</td>
              <td className="px-4 py-3">
                <StatusBadge tone={row.phoneClass === "VALID_MOBILE" ? "success" : "warning"}>
                  {row.phoneClass}
                </StatusBadge>
              </td>
              <td className="px-4 py-3">
                <StatusBadge
                  tone={row.fit === "HIGH" ? "success" : row.fit === "MEDIUM" ? "info" : "neutral"}
                >
                  {row.fit}
                </StatusBadge>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export type LeadVaultPageProps = { client?: LeadDataClient; connectToRuntime?: boolean };

function LeadVaultRuntimePage() {
  const runtime = useEvaV11Runtime();
  const accessToken = useAuthStore((state) => state.session?.access_token);
  const resolvedClient = useMemo(
    () =>
      resolveLeadDataClient({
        tenantId: runtime.data?.empresaId,
        empresaId: runtime.data?.empresaId,
        ownerCLevel: runtime.data?.ownerCLevel === true,
        transport: createSameOriginLeadDataTransport({ accessToken }),
      }),
    [accessToken, runtime.data?.empresaId, runtime.data?.ownerCLevel],
  );
  return (
    <LeadVaultContent
      key={`${runtime.data?.userId ?? "no-user"}:${runtime.data?.empresaId ?? "no-company"}`}
      client={resolvedClient.client}
    />
  );
}

export default function LeadVaultPage({ client, connectToRuntime = false }: LeadVaultPageProps) {
  if (client || !connectToRuntime)
    return <LeadVaultContent client={client ?? mockLeadDataClient} />;
  return <LeadVaultRuntimePage />;
}

function LeadVaultContent({ client: activeClient }: { client: LeadDataClient }) {
  const [overview, setOverview] = useState<LeadVaultOverview | null>(null);
  const [filters, setFilters] = useState<LeadVaultFilters>(DEFAULT_LEAD_VAULT_FILTERS);
  const [result, setResult] = useState<LeadVaultSegmentResult | null>(null);
  const [sample, setSample] = useState<LeadVaultSampleRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [readError, setReadError] = useState<string | null>(null);
  const [queryText, setQueryText] = useState("");
  const [savedSegments, setSavedSegments] = useState<LeadVaultFilters[]>([]);
  const reads = useRef({ context: 0, operation: 0 });

  useEffect(() => {
    const activeReads = reads.current;
    const context = ++activeReads.context;
    const current = () => activeReads.context === context;
    activeReads.operation++;
    setSavedSegments([]);
    setOverview(null);
    setResult(null);
    setSample([]);
    setReadError(null);
    setLoading(true);
    void Promise.all([
      activeClient.getOverview(),
      activeClient.previewSegment(DEFAULT_LEAD_VAULT_FILTERS),
      activeClient.getSample(DEFAULT_LEAD_VAULT_FILTERS),
    ])
      .then(([nextOverview, nextResult, nextSample]) => {
        if (!current()) return;
        setOverview(nextOverview);
        setResult(nextResult);
        setSample(nextSample);
        setReadError(null);
      })
      .catch((error: unknown) => {
        if (!current()) return;
        setReadError(error instanceof Error ? error.message : "LEAD_DATA_UNAVAILABLE");
      })
      .finally(() => {
        if (current()) setLoading(false);
      });
    return () => {
      activeReads.context++;
      activeReads.operation++;
    };
  }, [activeClient]);

  const metricIcon = {
    total: Database,
    active: Building2,
    mei: UsersRound,
    ifood: Store,
    whatsappValid: MessageCircleMore,
    eligible: Target,
  } as const;

  const update = <K extends keyof LeadVaultFilters>(key: K, value: LeadVaultFilters[K]) =>
    setFilters((current) => ({ ...current, [key]: value }));

  const applyFilters = async (next = filters) => {
    const context = reads.current.context;
    const operation = ++reads.current.operation;
    const current = () =>
      reads.current.context === context && reads.current.operation === operation;
    setLoading(true);
    try {
      const [nextResult, nextSample] = await Promise.all([
        activeClient.previewSegment(next),
        activeClient.getSample(next),
      ]);
      if (!current()) return false;
      setResult(nextResult);
      setSample(nextSample);
      setReadError(null);
      return true;
    } catch (error) {
      if (!current()) return false;
      setReadError(error instanceof Error ? error.message : "LEAD_DATA_UNAVAILABLE");
      return false;
    } finally {
      if (current()) setLoading(false);
    }
  };

  const applyPreset = async (preset: (typeof LEAD_VAULT_PRESETS)[number]) => {
    const next = { ...DEFAULT_LEAD_VAULT_FILTERS, ...preset.filters };
    setFilters(next);
    if (await applyFilters(next)) toast.success(`Preset "${preset.title}" aplicado.`);
  };

  const calculateExact = async () => {
    const context = reads.current.context;
    const operation = ++reads.current.operation;
    const current = () =>
      reads.current.context === context && reads.current.operation === operation;
    setLoading(true);
    try {
      const exactResult = await activeClient.exactCount(filters);
      if (!current()) return;
      setResult(exactResult);
      setReadError(null);
      toast.success("Contagem atualizada pelo cliente de dados selecionado.");
    } catch (error) {
      if (!current()) return;
      setReadError(error instanceof Error ? error.message : "LEAD_DATA_UNAVAILABLE");
    } finally {
      if (current()) setLoading(false);
    }
  };

  const askEva = () => {
    if (!queryText.trim()) return;
    toast.info(
      "EVA Intelligence ainda não está conectada nesta entrega. Nenhuma consulta externa foi executada.",
    );
  };

  const resultCards = useMemo(
    () => [
      {
        label: "Universo",
        value: result?.universe ?? 0,
        helper: "Atende ao filtro de negócio",
        tone: "info" as const,
      },
      {
        label: "Contatáveis",
        value: result?.contactable ?? 0,
        helper: "Canal tecnicamente utilizável",
        tone: "warning" as const,
      },
      {
        label: "Elegíveis agora",
        value: result?.eligible ?? 0,
        helper: "Após gates operacionais",
        tone: "success" as const,
      },
    ],
    [result],
  );

  if (readError && !overview) {
    return (
      <GlassCard className="p-6">
        <div role="alert">
          <p className="font-medium">Lead Data indisponível</p>
          <p className="mt-2 text-sm text-muted-foreground">
            {readError}. Nenhuma consulta externa ou ação de campanha foi executada.
          </p>
        </div>
      </GlassCard>
    );
  }

  if (!overview) {
    return (
      <div className="py-16 text-center text-sm text-muted-foreground">Carregando Lead Vault…</div>
    );
  }

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="CRM · Base de prospecção"
        title="Lead Vault"
        description="Visão centralizada do universo de leads da Yatta. Nesta entrega o front usa fixtures controladas; nenhum número é produção, nenhuma ação inicia campanha e externalEffects: false."
        meta={[
          { label: "Modo", value: overview.dataMode, tone: "warning" },
          { label: "Fonte", value: overview.sourceLabel },
          { label: "Freshness", value: overview.freshness },
        ]}
        actions={
          <>
            <Button variant="outline" disabled>
              <ShieldCheck className="mr-2 size-4" />
              Efeitos OFF
            </Button>
            <Button onClick={() => void applyFilters()} disabled={loading}>
              <Search className="mr-2 size-4" />
              Atualizar visão
            </Button>
          </>
        }
      />

      {readError ? (
        <div role="alert" className="rounded-xl border border-destructive/40 p-4 text-sm">
          Não foi possível atualizar os dados: {readError}. Os resultados anteriores permanecem
          visíveis; não representam os filtros solicitados.
        </div>
      ) : null}
      <SurfaceHint
        icon={Database}
        title="Lead Vault não é um CRM com milhões de linhas"
        description="Aqui a EVA mostra e segmenta o universo massivo. O CRM operacional continua separado e recebe somente leads que entram na jornada."
      />

      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3 2xl:grid-cols-6">
        {overview.metrics.map((metric) => (
          <MetricCard
            key={metric.key}
            label={metric.label}
            value={number.format(metric.value)}
            helper={`${metric.helper} · ${metric.evidenceClass}`}
            icon={metricIcon[metric.key]}
            tone={
              metric.key === "eligible"
                ? "success"
                : metric.key === "whatsappValid"
                  ? "info"
                  : "neutral"
            }
          />
        ))}
      </div>

      <GlassCard className="p-5">
        <div className="flex flex-col gap-4 xl:flex-row xl:items-end xl:justify-between">
          <div>
            <h2 className="text-lg font-semibold">Segmentos rápidos</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Perguntas comerciais recorrentes já transformadas em filtros.
            </p>
          </div>
          <div className="flex flex-wrap gap-2">
            {LEAD_VAULT_PRESETS.map((preset) => (
              <Button key={preset.id} variant="outline" onClick={() => void applyPreset(preset)}>
                <Sparkles className="mr-2 size-4" />
                {preset.title}
              </Button>
            ))}
          </div>
        </div>
      </GlassCard>

      <GlassCard className="space-y-5 p-5">
        <div>
          <h2 className="text-lg font-semibold">Construir público</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            O mesmo contrato será usado pelo Lead Data API real. Nenhum SQL livre chega ao browser.
          </p>
        </div>

        <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
          <div>
            <Label>Fonte</Label>
            <Select
              value={filters.source}
              onValueChange={(value) => update("source", value as LeadVaultFilters["source"])}
            >
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todas</SelectItem>
                <SelectItem value="RECEITA">Receita</SelectItem>
                <SelectItem value="IFOOD">iFood</SelectItem>
                <SelectItem value="RECEITA_IFOOD">Receita + iFood</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>MEI</Label>
            <Select
              value={filters.mei}
              onValueChange={(value) => update("mei", value as LeadVaultFilters["mei"])}
            >
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todos</SelectItem>
                <SelectItem value="YES">Somente MEI</SelectItem>
                <SelectItem value="NO">Não MEI</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>iFood</Label>
            <Select
              value={filters.ifood}
              onValueChange={(value) => update("ifood", value as LeadVaultFilters["ifood"])}
            >
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todos</SelectItem>
                <SelectItem value="YES">Com iFood</SelectItem>
                <SelectItem value="NO">Sem iFood</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>WhatsApp / telefone</Label>
            <Select
              value={filters.phone}
              onValueChange={(value) => update("phone", value as LeadVaultFilters["phone"])}
            >
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todos</SelectItem>
                <SelectItem value="VALID_MOBILE">WhatsApp válido</SelectItem>
                <SelectItem value="PROBABLE_MOBILE_REVIEW">Provável / revisar</SelectItem>
                <SelectItem value="LANDLINE">Fixo</SelectItem>
                <SelectItem value="AMBIGUOUS">Ambíguo</SelectItem>
                <SelectItem value="INVALID">Inválido</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Mercado</Label>
            <Select value={filters.market} onValueChange={(value) => update("market", value)}>
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todos</SelectItem>
                <SelectItem value="FOOD_SERVICE">Alimentação</SelectItem>
                <SelectItem value="DELIVERY_LOGISTICS">Entregas / Motoboys</SelectItem>
                <SelectItem value="BEAUTY">Beleza</SelectItem>
                <SelectItem value="HEALTH">Saúde</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>UF</Label>
            <Select value={filters.uf} onValueChange={(value) => update("uf", value)}>
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Brasil</SelectItem>
                <SelectItem value="SP">São Paulo</SelectItem>
                <SelectItem value="MG">Minas Gerais</SelectItem>
                <SelectItem value="PR">Paraná</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>CNAE</Label>
            <Input
              className="mt-2"
              value={filters.cnae}
              onChange={(event) => update("cnae", event.target.value)}
              placeholder="Código ou descrição"
            />
          </div>
          <div>
            <Label>Fit MobiMedical</Label>
            <Select
              value={filters.fit}
              onValueChange={(value) => update("fit", value as LeadVaultFilters["fit"])}
            >
              <SelectTrigger className="mt-2">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="ALL">Todos</SelectItem>
                <SelectItem value="HIGH">Alto</SelectItem>
                <SelectItem value="MEDIUM">Médio</SelectItem>
                <SelectItem value="LOW">Baixo</SelectItem>
                <SelectItem value="UNASSESSED">Não avaliado</SelectItem>
              </SelectContent>
            </Select>
          </div>
        </div>

        <div className="flex flex-wrap gap-2">
          <Button onClick={() => void applyFilters()} disabled={loading}>
            <Search className="mr-2 size-4" />
            Aplicar filtros
          </Button>
          <Button variant="ghost" onClick={() => setFilters(DEFAULT_LEAD_VAULT_FILTERS)}>
            Limpar
          </Button>
        </div>
      </GlassCard>

      <div className="grid gap-4 md:grid-cols-3">
        {resultCards.map((card, index) => (
          <MetricCard
            key={card.label}
            label={card.label}
            value={number.format(card.value)}
            helper={card.helper}
            icon={[Database, MessageCircleMore, CheckCircle2][index]}
            tone={card.tone}
            delta={result?.estimated ? "ESTIMATIVA" : "EXATO"}
          />
        ))}
      </div>

      <GlassCard className="p-5">
        <div className="grid gap-4 sm:grid-cols-3">
          <div>
            <p className="text-xs uppercase tracking-[0.16em] text-muted-foreground">Suprimidos</p>
            <p className="mt-2 text-2xl font-semibold">{number.format(result?.suppressed ?? 0)}</p>
          </div>
          <div>
            <p className="text-xs uppercase tracking-[0.16em] text-muted-foreground">Duplicados</p>
            <p className="mt-2 text-2xl font-semibold">{number.format(result?.duplicates ?? 0)}</p>
          </div>
          <div>
            <p className="text-xs uppercase tracking-[0.16em] text-muted-foreground">Dados stale</p>
            <p className="mt-2 text-2xl font-semibold">{number.format(result?.stale ?? 0)}</p>
          </div>
        </div>
        <div className="mt-5 flex flex-wrap gap-2">
          <Button
            variant="outline"
            onClick={() => {
              setSavedSegments((current) => [...current, { ...filters }]);
              toast.success("Filtros salvos nesta tela. Serão descartados ao sair ou recarregar.");
            }}
          >
            Salvar segmento
          </Button>
          <Button variant="outline" onClick={() => void calculateExact()} disabled={loading}>
            Calcular público exato
          </Button>
          <Button disabled>Criar campanha pausada</Button>
        </div>
      </GlassCard>

      <SectionTabs
        title="Explorar a base"
        description="Breakdowns determinísticos preparados para a conexão com o Intelligence Node."
        tabs={[
          {
            value: "overview",
            label: "Visão geral",
            content: <BreakdownTable rows={overview.markets} />,
          },
          { value: "ifood", label: "iFood", content: <BreakdownTable rows={overview.ifood} /> },
          {
            value: "markets",
            label: "Mercados / CNAE",
            content: <BreakdownTable rows={overview.markets} />,
          },
          {
            value: "geo",
            label: "Geografia",
            content: <BreakdownTable rows={overview.geography} />,
          },
          {
            value: "quality",
            label: "Qualidade",
            content: (
              <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
                {overview.quality.map((item) => (
                  <div key={item.label} className="rounded-2xl border border-border/70 p-4">
                    <p className="text-sm font-medium">{item.label}</p>
                    <p className="mt-2 text-2xl font-semibold">{item.valuePct.toFixed(1)}%</p>
                    <p className="mt-1 text-xs text-muted-foreground">{item.helper}</p>
                  </div>
                ))}
              </div>
            ),
          },
          {
            value: "sample",
            label: "Amostra",
            badge: String(sample.length),
            content: <SampleTable rows={sample} />,
          },
          {
            value: "saved",
            label: "Segmentos salvos",
            content: (
              <div className="rounded-2xl border border-dashed border-border/70 p-8 text-center">
                <Target className="mx-auto size-6 text-primary" />
                <p className="mt-3 font-medium">
                  {savedSegments.length
                    ? "Filtros salvos nesta tela"
                    : "Nenhum segmento salvo nesta tela"}
                </p>
                <p className="mt-1 text-sm text-muted-foreground">
                  Apenas filtros em memória, sem contatos ou resultados. Descartados ao sair,
                  recarregar ou trocar o contexto de dados; não são campanhas nem snapshots.
                </p>
                <div className="mt-4 flex flex-wrap justify-center gap-2">
                  {savedSegments.map((saved, index) => (
                    <Button
                      key={index}
                      variant="outline"
                      disabled={loading}
                      onClick={() => {
                        setFilters({ ...saved });
                        void applyFilters(saved);
                      }}
                    >
                      Restaurar segmento {index + 1}
                    </Button>
                  ))}
                </div>
              </div>
            ),
          },
        ]}
      />

      <GlassCard className="p-5">
        <div className="flex items-start gap-3">
          <div className="grid size-11 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
            <Bot className="size-5" />
          </div>
          <div className="min-w-0 flex-1">
            <h2 className="font-semibold">Pergunte à EVA sobre a base</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Na próxima entrega a EVA traduz linguagem natural em filtros permitidos; o banco
              continuará calculando as contagens.
            </p>
            <div className="mt-4 flex flex-col gap-2 sm:flex-row">
              <Input
                value={queryText}
                onChange={(event) => setQueryText(event.target.value)}
                placeholder="Ex.: quantos restaurantes do iFood em MG têm WhatsApp válido?"
                onKeyDown={(event) => {
                  if (event.key === "Enter") askEva();
                }}
              />
              <Button onClick={askEva} disabled={!queryText.trim()}>
                <WandSparkles className="mr-2 size-4" />
                Perguntar
              </Button>
            </div>
          </div>
        </div>
      </GlassCard>
    </div>
  );
}

import { useMemo, useState } from "react";
import { Navigate, useNavigate } from "react-router-dom";
import { format } from "date-fns";
import { ptBR } from "date-fns/locale";
import type { DateRange } from "react-day-picker";
import {
  Bot,
  CalendarIcon,
  Download,
  FileSpreadsheet,
  FileText,
  Info,
  Mail,
  MessageCircle,
  Percent,
  Send,
  Sparkles,
  Stethoscope,
  TrendingUp,
} from "lucide-react";
import { Alert, AlertDescription } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuCheckboxItem,
  DropdownMenuContent,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Calendar } from "@/components/ui/calendar";
import { ChartContainer, ChartTooltip, ChartTooltipContent } from "@/components/ui/chart";
import { ReportPresetControls } from "@/components/reports/ReportPresetControls";
import {
  useReports,
  type AgentReportRow,
  type CampaignReportRow,
  type GeographyReportRow,
  type ReportFilters,
  type ReportOption,
} from "@/hooks/useReports";
import { useUserRole } from "@/hooks/useUserRole";
import {
  exportReportCSV,
  exportReportXLSX,
  type ReportExportData,
  type ReportExportMeta,
} from "@/lib/reportsExport";
import { exportOverviewPDF } from "@/lib/reportsPdf";
import { toast } from "sonner";
import { looksPortuguese } from "@/lib/eva/conversation-errors";
import { CartesianGrid, Line, LineChart, XAxis, YAxis } from "recharts";
import { EmptyState, GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";

type ExportKind = "pdf" | "csv" | "xlsx" | null;

function formatNumber(value: number) {
  return value.toLocaleString("pt-BR");
}

function findOptionLabel(
  options: ReportOption[],
  selected: string | undefined,
  emptyLabel = "Todos",
) {
  if (!selected || selected === "all") return emptyLabel;
  return options.find((option) => option.id === selected)?.name ?? selected;
}

function buildPeriodLabel(filters: ReportFilters) {
  if (filters.period === "today") return "Hoje";
  if (filters.period === "7d") return "Últimos 7 dias";
  if (filters.period === "30d") return "Últimos 30 dias";

  if (filters.from && filters.to) {
    return `${format(filters.from, "dd/MM/yyyy")} - ${format(filters.to, "dd/MM/yyyy")}`;
  }

  return "Personalizado";
}

function buildStatusesLabel(statuses: string[]) {
  if (statuses.length === 0) return "Todos";
  if (statuses.length === 1) return statuses[0];
  return `${statuses.length} selecionados`;
}

function ReportSectionTable({
  title,
  description,
  emptyMessage,
  headers,
  rows,
}: {
  title: string;
  description: string;
  emptyMessage: string;
  headers: string[];
  rows: string[][];
}) {
  return (
    <GlassCard className="p-4">
      <div className="mb-4">
        <h3 className="text-base font-semibold text-foreground">{title}</h3>
        <p className="text-sm text-muted-foreground">{description}</p>
      </div>

      {rows.length === 0 ? (
        <p className="text-sm text-muted-foreground">{emptyMessage}</p>
      ) : (
        <div className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                {headers.map((header) => (
                  <TableHead key={header}>{header}</TableHead>
                ))}
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((row, rowIndex) => (
                <TableRow key={`${title}-${rowIndex}`}>
                  {row.map((cell, cellIndex) => (
                    <TableCell
                      key={`${title}-${rowIndex}-${cellIndex}`}
                      className={cellIndex > 0 ? "text-right" : undefined}
                    >
                      {cell}
                    </TableCell>
                  ))}
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </div>
      )}
    </GlassCard>
  );
}

export default function ReportsPage() {
  const { isClient, loading: roleLoading } = useUserRole();
  const navigate = useNavigate();
  const [filters, setFilters] = useState<ReportFilters>({
    channel: "whatsapp",
    period: "30d",
    agentId: "all",
    deviceId: "all",
    campaignId: "all",
    statuses: [],
    ddd: undefined,
    state: undefined,
    macroRegion: undefined,
  });
  const {
    totals,
    rows,
    daily,
    byCampaign,
    byGeography,
    filteredRecords,
    recordsTruncated,
    agents,
    devices,
    campaigns,
    statuses,
    ddds,
    states,
    macroRegions,
    historicalEstimatedCount,
    loading,
    error,
  } = useReports(filters);
  const [exporting, setExporting] = useState<ExportKind>(null);

  const periodLabel = buildPeriodLabel(filters);
  const channelLabel = filters.channel === "email" ? "E-mail" : "WhatsApp";
  const agentLabel = findOptionLabel(agents, filters.agentId);
  const deviceLabel = findOptionLabel(devices, filters.deviceId);
  const campaignLabel = findOptionLabel(campaigns, filters.campaignId);
  const statusesLabel = buildStatusesLabel(filters.statuses);
  const dddLabel = filters.ddd?.trim() || "Todos";
  const stateLabel = filters.state?.trim() || "Todos";
  const macroRegionLabel = filters.macroRegion?.trim() || "Todas";

  const exportMeta = useMemo<ReportExportMeta>(
    () => ({
      channelLabel,
      periodLabel,
      agentLabel,
      deviceLabel,
      campaignLabel,
      statusesLabel,
      dddLabel,
      stateLabel,
      macroRegionLabel,
    }),
    [
      agentLabel,
      campaignLabel,
      channelLabel,
      dddLabel,
      deviceLabel,
      macroRegionLabel,
      periodLabel,
      stateLabel,
      statusesLabel,
    ],
  );

  const exportData = useMemo<ReportExportData>(
    () => ({
      summary: totals,
      daily,
      byAgent: rows,
      byCampaign,
      byGeography,
      filteredRecords,
      recordsTruncated,
      historicalEstimatedCount,
    }),
    [
      byCampaign,
      byGeography,
      daily,
      filteredRecords,
      historicalEstimatedCount,
      recordsTruncated,
      rows,
      totals,
    ],
  );

  const hasData =
    Boolean(totals) ||
    daily.length > 0 ||
    rows.length > 0 ||
    byCampaign.length > 0 ||
    byGeography.length > 0 ||
    filteredRecords.length > 0;

  const kpis = useMemo(
    () =>
      filters.channel === "email"
        ? [
            {
              title: "Aceitos pelo provedor",
              value: totals?.prospected ?? 0,
              icon: Send,
              tone: "info" as const,
              helper: "E-mails aceitos pelo provedor no recorte filtrado.",
            },
            {
              title: "Entregues",
              value: totals?.delivered ?? 0,
              icon: Mail,
              tone: "success" as const,
              helper: "Confirmações recebidas pelo webhook do provedor.",
            },
            {
              title: "Bounces e denúncias",
              value: (totals?.bounced ?? 0) + (totals?.complained ?? 0),
              icon: MessageCircle,
              tone: "danger" as const,
              helper: "Endereços bloqueados automaticamente contra novos envios.",
            },
            {
              title: "Sem confirmação",
              value: totals?.delivery_unknown ?? 0,
              icon: TrendingUp,
              tone: "warning" as const,
              helper: "Exigem resolução manual; não há reenvio automático.",
            },
          ]
        : [
            {
              title: "Prospectados",
              value: totals?.prospected ?? 0,
              icon: Send,
              tone: "info" as const,
              helper: "Contatos enviados dentro do recorte filtrado.",
            },
            {
              title: "Respostas",
              value: totals?.replies ?? 0,
              icon: MessageCircle,
              tone: "success" as const,
              helper: "Conversas que responderam após o envio.",
            },
            {
              title: "% Resposta",
              value: `${totals?.reply_rate ?? 0}%`,
              icon: TrendingUp,
              tone: "warning" as const,
              helper: "Respostas sobre contatos prospectados.",
            },
            {
              title: "Contas criadas pela IA",
              value: totals?.clinic_accounts ?? 0,
              icon: Stethoscope,
              tone: "neutral" as const,
              helper: "Cadastros concluídos pela IA no período.",
            },
            {
              title: "% Conversão",
              value: `${totals?.conversion_rate ?? 0}%`,
              icon: Percent,
              tone: "success" as const,
              helper: "Conversas respondidas que viraram conta criada.",
            },
          ],
    [filters.channel, totals],
  );

  const agentRows = useMemo(
    () =>
      rows.map((row: AgentReportRow) => [
        row.agent_name,
        row.device_name ?? "-",
        formatNumber(row.prospected),
        formatNumber(row.replies),
        `${row.reply_rate}%`,
        formatNumber(row.clinic_accounts),
        `${row.conversion_rate}%`,
      ]),
    [rows],
  );

  const campaignRows = useMemo(
    () =>
      byCampaign.map((row: CampaignReportRow) => [
        row.campaign_name,
        formatNumber(row.prospected),
        formatNumber(row.replies),
        `${row.reply_rate}%`,
        formatNumber(row.clinic_accounts),
        `${row.conversion_rate}%`,
      ]),
    [byCampaign],
  );

  const geographyRows = useMemo(
    () =>
      byGeography.map((row: GeographyReportRow) => [
        row.geography_label,
        formatNumber(row.prospected),
        formatNumber(row.replies),
        `${row.reply_rate}%`,
        formatNumber(row.clinic_accounts),
        `${row.conversion_rate}%`,
      ]),
    [byGeography],
  );

  const runExport = async (kind: Exclude<ExportKind, null>, action: () => void | Promise<void>) => {
    setExporting(kind);
    try {
      await action();
      toast.success(`Exportação ${kind.toUpperCase()} concluída`);
    } catch (cause) {
      console.error(`[reports] export ${kind} failed`, cause);
      toast.error(`Falha ao exportar ${kind.toUpperCase()}`);
    } finally {
      setExporting(null);
    }
  };

  const toggleStatus = (value: string) => {
    setFilters((current) => ({
      ...current,
      statuses: current.statuses.includes(value)
        ? current.statuses.filter((status) => status !== value)
        : [...current.statuses, value],
    }));
  };

  const resetFilters = () => {
    setFilters({
      channel: "whatsapp",
      period: "30d",
      agentId: "all",
      deviceId: "all",
      campaignId: "all",
      statuses: [],
      ddd: undefined,
      state: undefined,
      macroRegion: undefined,
    });
  };

  if (roleLoading) return null;
  if (isClient) return <Navigate to="/inbox" replace />;

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Operação EVA"
        title="Relatórios"
        description="Visão operacional consolidada, com filtros e exportações por agente, campanha e geografia."
        meta={[
          { label: "Canal", value: channelLabel, tone: "info" },
          { label: "Período", value: periodLabel },
          { label: "Agente", value: agentLabel },
          { label: "Dispositivo", value: deviceLabel },
          { label: "Campanha", value: campaignLabel },
        ]}
        actions={
          <>
            <ReportPresetControls filters={filters} onApply={setFilters} />
            <Button
              variant="outline"
              size="sm"
              onClick={() => runExport("pdf", () => exportOverviewPDF(exportData, exportMeta))}
              disabled={!hasData || exporting !== null}
            >
              <FileText className="mr-2 h-4 w-4" />
              {exporting === "pdf" ? "Gerando..." : "Exportar PDF"}
            </Button>
          </>
        }
      />

      <GlassCard className="p-4 sm:p-5">
        <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Canal</label>
            <Select
              value={filters.channel}
              onValueChange={(value) =>
                setFilters((current) => ({
                  ...current,
                  channel: value as ReportFilters["channel"],
                  agentId: value === "email" ? "all" : current.agentId,
                  deviceId: value === "email" ? "all" : current.deviceId,
                  statuses: [],
                }))
              }
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="whatsapp">WhatsApp</SelectItem>
                <SelectItem value="email">E-mail</SelectItem>
              </SelectContent>
            </Select>
          </div>
          {filters.channel === "email" ? (
            <div className="space-y-1">
              <label className="text-xs text-muted-foreground">Tipo de campanha</label>
              <Select
                value={filters.campaignCategory ?? "all"}
                onValueChange={(value) =>
                  setFilters((current) => ({
                    ...current,
                    campaignCategory:
                      value === "all" ? undefined : (value as "marketing" | "transactional"),
                  }))
                }
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">Todos</SelectItem>
                  <SelectItem value="marketing">Marketing</SelectItem>
                  <SelectItem value="transactional">Transacional</SelectItem>
                </SelectContent>
              </Select>
            </div>
          ) : null}
          <div className="space-y-1">
            <label className="text-xs text-muted-foreground" htmlFor="report-period">
              Período
            </label>
            <Select
              value={filters.period}
              onValueChange={(value) => {
                const period = value as ReportFilters["period"];
                if (period === "custom") {
                  const to = new Date();
                  const from = new Date();
                  from.setDate(from.getDate() - 6);
                  from.setHours(0, 0, 0, 0);
                  to.setHours(23, 59, 59, 999);
                  setFilters((current) => ({
                    ...current,
                    period,
                    from: current.from ?? from,
                    to: current.to ?? to,
                  }));
                  return;
                }

                setFilters((current) => ({
                  ...current,
                  period,
                  from: undefined,
                  to: undefined,
                }));
              }}
            >
              <SelectTrigger id="report-period">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="today">Hoje</SelectItem>
                <SelectItem value="7d">Últimos 7 dias</SelectItem>
                <SelectItem value="30d">Últimos 30 dias</SelectItem>
                <SelectItem value="custom">Personalizado</SelectItem>
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Intervalo</label>
            <Popover>
              <PopoverTrigger asChild>
                <Button variant="outline" className="w-full justify-start font-normal">
                  <CalendarIcon className="mr-2 h-4 w-4" />
                  {filters.period === "custom" && filters.from && filters.to
                    ? `${format(filters.from, "dd/MM/yyyy")} - ${format(filters.to, "dd/MM/yyyy")}`
                    : "Selecionar datas"}
                </Button>
              </PopoverTrigger>
              <PopoverContent className="w-auto p-0 pointer-events-auto" align="start">
                <Calendar
                  mode="range"
                  locale={ptBR}
                  numberOfMonths={2}
                  defaultMonth={filters.from ?? new Date()}
                  selected={{ from: filters.from, to: filters.to } as DateRange}
                  onSelect={(range) => {
                    const from = range?.from;
                    const to = range?.to ?? range?.from;
                    if (!from || !to) return;

                    const normalizedFrom = new Date(from);
                    normalizedFrom.setHours(0, 0, 0, 0);
                    const normalizedTo = new Date(to);
                    normalizedTo.setHours(23, 59, 59, 999);

                    setFilters((current) => ({
                      ...current,
                      period: "custom",
                      from: normalizedFrom,
                      to: normalizedTo,
                    }));
                  }}
                  disabled={(date) => date > new Date()}
                  className="p-3 pointer-events-auto"
                />
              </PopoverContent>
            </Popover>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Agente</label>
            <Select
              value={filters.agentId ?? "all"}
              onValueChange={(value) => setFilters((current) => ({ ...current, agentId: value }))}
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todos</SelectItem>
                {agents.map((agent) => (
                  <SelectItem key={agent.id} value={agent.id}>
                    {agent.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Dispositivo</label>
            <Select
              value={filters.deviceId ?? "all"}
              onValueChange={(value) => setFilters((current) => ({ ...current, deviceId: value }))}
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todos</SelectItem>
                {devices.map((device) => (
                  <SelectItem key={device.id} value={device.id}>
                    {device.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Campanha</label>
            <Select
              value={filters.campaignId ?? "all"}
              onValueChange={(value) =>
                setFilters((current) => ({ ...current, campaignId: value }))
              }
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todas</SelectItem>
                {campaigns.map((campaign) => (
                  <SelectItem key={campaign.id} value={campaign.id}>
                    {campaign.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Status</label>
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="outline" className="w-full justify-between font-normal">
                  <span className="truncate">{statusesLabel}</span>
                  <Download className="ml-2 h-4 w-4 shrink-0 opacity-60" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="start" className="w-64">
                <DropdownMenuLabel>Status incluídos</DropdownMenuLabel>
                <DropdownMenuSeparator />
                {statuses.length === 0 ? (
                  <div className="px-2 py-2 text-sm text-muted-foreground">
                    Nenhum status disponível para filtrar.
                  </div>
                ) : (
                  statuses.map((status) => (
                    <DropdownMenuCheckboxItem
                      key={status}
                      checked={filters.statuses.includes(status)}
                      onCheckedChange={() => toggleStatus(status)}
                    >
                      {status}
                    </DropdownMenuCheckboxItem>
                  ))
                )}
              </DropdownMenuContent>
            </DropdownMenu>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">DDD</label>
            <Select
              value={filters.ddd ?? "all"}
              onValueChange={(value) =>
                setFilters((current) => ({
                  ...current,
                  ddd: value === "all" ? undefined : value,
                }))
              }
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todos</SelectItem>
                {ddds.map((ddd) => (
                  <SelectItem key={ddd} value={ddd}>
                    {ddd}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Estado</label>
            <Select
              value={filters.state ?? "all"}
              onValueChange={(value) =>
                setFilters((current) => ({
                  ...current,
                  state: value === "all" ? undefined : value,
                }))
              }
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todos</SelectItem>
                {states.map((state) => (
                  <SelectItem key={state} value={state}>
                    {state}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1">
            <label className="text-xs text-muted-foreground">Macrorregião</label>
            <Select
              value={filters.macroRegion ?? "all"}
              onValueChange={(value) =>
                setFilters((current) => ({
                  ...current,
                  macroRegion: value === "all" ? undefined : value,
                }))
              }
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todas</SelectItem>
                {macroRegions.map((macroRegion) => (
                  <SelectItem key={macroRegion} value={macroRegion}>
                    {macroRegion}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>

        <div className="mt-4 flex flex-wrap items-center justify-between gap-3 border-t border-border pt-4">
          <div className="flex flex-wrap items-center gap-2 text-sm text-muted-foreground">
            <StatusBadge tone="info">
              Base histórica estimada: {formatNumber(historicalEstimatedCount)}
            </StatusBadge>
            {recordsTruncated ? (
              <StatusBadge tone="warning">Exportação limitada a 10.000 registros</StatusBadge>
            ) : null}
            <span>Status ativos: {statusesLabel}</span>
          </div>
          <Button variant="ghost" size="sm" onClick={resetFilters}>
            Limpar filtros
          </Button>
        </div>
      </GlassCard>

      {error ? (
        <Alert variant="destructive">
          <AlertDescription>
            Não foi possível carregar os relatórios agora. Tente de novo em alguns segundos.
            {looksPortuguese(error.message) ? ` Detalhe: ${error.message}` : ""}
          </AlertDescription>
        </Alert>
      ) : null}

      <Tabs defaultValue="overview" className="space-y-4">
        <TabsList className="w-full justify-start overflow-x-auto">
          <TabsTrigger value="overview">Visão geral</TabsTrigger>
          <TabsTrigger value="detailed">Detalhamento</TabsTrigger>
        </TabsList>

        <TabsContent value="overview" className="space-y-6">
          {loading ? (
            <GlassCard className="flex justify-center py-16">
              <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
            </GlassCard>
          ) : !hasData ? (
            <EmptyState
              title="Sem dados para os filtros selecionados"
              description="Ajuste os filtros ou amplie o período para consultar o relatório operacional."
              icon={Bot}
            />
          ) : (
            <>
              <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
                {kpis.map((card) => (
                  <MetricCard
                    key={card.title}
                    label={card.title}
                    value={card.value}
                    helper={card.helper}
                    icon={card.icon}
                    tone={card.tone}
                  />
                ))}
              </div>

              <GlassCard className="border border-border bg-foreground/[0.03] p-4 sm:p-5">
                <Alert className="border-0 bg-transparent p-0">
                  <Info className="h-4 w-4" />
                  <AlertDescription className="space-y-2 text-xs leading-relaxed">
                    <p className="font-semibold text-foreground">Fonte e recorte</p>
                    <ul className="list-disc space-y-1 pl-5">
                      <li>Os números vêm direto do banco da EVA, sem estimativa feita na tela.</li>
                      <li>
                        Os filtros escolhidos acima valem para todos os quadros e exportações.
                      </li>
                      <li>
                        Falhas de leitura aparecem na interface e nas exportações; nada é tratado
                        silenciosamente.
                      </li>
                    </ul>
                  </AlertDescription>
                </Alert>
              </GlassCard>

              <GlassCard className="p-4 sm:p-5">
                <div className="mb-4 flex items-center justify-between gap-3">
                  <div>
                    <h2 className="text-lg font-semibold text-foreground">Evolução no período</h2>
                    <p className="text-sm text-muted-foreground">
                      Prospectados, respostas e contas criadas ao longo do recorte filtrado.
                    </p>
                  </div>
                  <StatusBadge tone="info">Dados do banco</StatusBadge>
                </div>

                <ChartContainer
                  className="h-72 w-full"
                  config={{
                    prospected: { label: "Prospectados", color: "hsl(var(--primary))" },
                    replies: { label: "Respostas", color: "hsl(var(--info))" },
                    clinic_accounts: { label: "Contas criadas", color: "hsl(263, 70%, 60%)" },
                  }}
                >
                  <LineChart data={daily}>
                    <CartesianGrid strokeDasharray="3 3" />
                    <XAxis dataKey="date" tickFormatter={(value) => String(value).slice(5)} />
                    <YAxis allowDecimals={false} />
                    <ChartTooltip content={<ChartTooltipContent />} />
                    <Line
                      type="monotone"
                      dataKey="prospected"
                      stroke="var(--color-prospected)"
                      strokeWidth={2}
                      dot={false}
                    />
                    <Line
                      type="monotone"
                      dataKey="replies"
                      stroke="var(--color-replies)"
                      strokeWidth={2}
                      dot={false}
                    />
                    <Line
                      type="monotone"
                      dataKey="clinic_accounts"
                      stroke="var(--color-clinic_accounts)"
                      strokeWidth={2}
                      dot={false}
                    />
                  </LineChart>
                </ChartContainer>
              </GlassCard>
            </>
          )}
        </TabsContent>

        <TabsContent value="detailed" className="space-y-4">
          <div className="flex flex-wrap justify-end gap-2">
            <Button
              variant="outline"
              size="sm"
              onClick={() => runExport("csv", () => exportReportCSV(exportData, exportMeta))}
              disabled={!hasData || exporting !== null}
            >
              <Download className="mr-2 h-4 w-4" />
              {exporting === "csv" ? "Gerando..." : "Exportar CSV"}
            </Button>
            <Button
              variant="outline"
              size="sm"
              onClick={() => runExport("xlsx", () => exportReportXLSX(exportData, exportMeta))}
              disabled={!hasData || exporting !== null}
            >
              <FileSpreadsheet className="mr-2 h-4 w-4" />
              {exporting === "xlsx" ? "Gerando..." : "Exportar XLSX"}
            </Button>
          </div>

          {loading ? (
            <GlassCard className="flex justify-center py-16">
              <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
            </GlassCard>
          ) : !hasData ? (
            <EmptyState
              title="Sem detalhamento disponível"
              description="Nenhum agrupamento retornou dados para os filtros atuais."
              icon={Bot}
            />
          ) : (
            <div className="space-y-4">
              <ReportSectionTable
                title="Agentes"
                description="Desempenho consolidado por agente e dispositivo principal."
                emptyMessage="Nenhuma linha por agente neste recorte."
                headers={[
                  "Agente",
                  "Dispositivo",
                  "Prospectados",
                  "Respostas",
                  "% Resposta",
                  "Contas criadas",
                  "% Conversão",
                ]}
                rows={agentRows}
              />

              <ReportSectionTable
                title="Campanhas"
                description="Totais filtrados agrupados por campanha."
                emptyMessage="Nenhuma linha por campanha neste recorte."
                headers={[
                  "Campanha",
                  "Prospectados",
                  "Respostas",
                  "% Resposta",
                  "Contas criadas",
                  "% Conversão",
                ]}
                rows={campaignRows}
              />

              <ReportSectionTable
                title="Geografia"
                description="Quebra geográfica consolidada por DDD, estado ou macrorregião."
                emptyMessage="Nenhuma linha por região neste recorte."
                headers={[
                  "Geografia",
                  "Prospectados",
                  "Respostas",
                  "% Resposta",
                  "Contas criadas",
                  "% Conversão",
                ]}
                rows={geographyRows}
              />
            </div>
          )}
        </TabsContent>
      </Tabs>
    </div>
  );
}

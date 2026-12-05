import { useState } from "react";
import { LockKeyhole } from "lucide-react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader, SurfaceHint } from "@/components/eva";
import { OperatingWorkspacePage } from "@/components/eva/OperatingWorkspacePage";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  configureEvaFinanceWeeklyCompensation,
  EVA_FINANCE_DEFAULT_PROGRESSIVE_TIERS,
  getEvaFinanceWeeklyCloseOverview,
  publishEvaFinanceBusinessCalendar,
  submitEvaFinanceWeeklyClose,
  transitionEvaFinancePeriod,
  validateEvaFinanceWeeklyClose,
  type EvaFinanceWeeklyCloseOverview,
} from "@/lib/eva/v11/api";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { businessWeekStart } from "@/lib/eva/business-date";
import { formatDateBR, formatMoneyCents, formatPeriodBR } from "@/lib/eva/v11/format";
import { describeError } from "@/lib/eva/conversation-errors";

const CALENDAR_STATUS_LABELS: Record<string, string> = {
  draft: "rascunho",
  published: "publicado",
  active: "ativo",
  blocked: "bloqueado",
  archived: "arquivado",
};

function currentWeekStart() {
  return businessWeekStart();
}

function currentMonth() {
  const now = new Date();
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-01`;
}

export default function FinanceMonthCloseControlV11Page() {
  const runtime = useEvaV11Runtime();
  const queryClient = useQueryClient();
  const empresaId = runtime.data?.empresaId;
  const [period, setPeriod] = useState(currentMonth());
  const [reason, setReason] = useState("");
  const [weekStart, setWeekStart] = useState(currentWeekStart());
  const [businessUnitId, setBusinessUnitId] = useState("");
  const [weekReason, setWeekReason] = useState("");
  const [calendarYear, setCalendarYear] = useState(new Date().getFullYear());
  const [jurisdictionCode, setJurisdictionCode] = useState("BR");
  const [timezone, setTimezone] = useState("America/Sao_Paulo");
  const [calendarSource, setCalendarSource] = useState("");
  const [holidaysText, setHolidaysText] = useState("");
  const [calendarReason, setCalendarReason] = useState("");
  const [calendarIdempotencyKey, setCalendarIdempotencyKey] = useState("");
  const [compType, setCompType] = useState<"CLT" | "PJ" | "MEI">("CLT");
  const [compEffectiveFrom, setCompEffectiveFrom] = useState(currentWeekStart());
  const [compSource, setCompSource] = useState("");
  const [compTiersText, setCompTiersText] = useState(
    JSON.stringify(EVA_FINANCE_DEFAULT_PROGRESSIVE_TIERS),
  );
  const [guaranteedFloor, setGuaranteedFloor] = useState("");
  const [guaranteedFloorPeriod, setGuaranteedFloorPeriod] = useState<"week" | "month">("month");
  const [compReason, setCompReason] = useState("");
  const [compKey, setCompKey] = useState("");
  const businessUnits = useEvaV11ReadModel<{ units?: Array<{ id?: string; name?: string }> }>({
    name: "eva_business_units_summary",
    args: empresaId ? { p_empresa_id: empresaId } : {},
    enabled: Boolean(empresaId),
    queryOptions: { retry: false },
  });
  const weeklyKey = ["eva-finance-weekly-close", empresaId, businessUnitId, weekStart];
  const weekly = useQuery<EvaFinanceWeeklyCloseOverview>({
    queryKey: weeklyKey,
    enabled: Boolean(empresaId && weekStart),
    queryFn: () =>
      getEvaFinanceWeeklyCloseOverview({
        empresaId: empresaId!,
        businessUnitId: businessUnitId || null,
        weekStart,
      }),
  });
  const configureCompensation = useMutation({
    mutationFn: () => {
      if (!empresaId || !businessUnitId || !compSource.trim() || !compReason.trim())
        throw new Error("Unidade, fonte e motivo são obrigatórios.");
      let tiers: Array<{
        tierNumber: number;
        lowerBoundCents: number;
        upperBoundCents: number | null;
        rateBps: number;
      }>;
      try {
        tiers = JSON.parse(compTiersText);
        if (!Array.isArray(tiers)) throw new Error();
      } catch {
        throw new Error("Faixas devem ser um array JSON válido.");
      }
      const requiresGuaranteedFloor = compType === "MEI";
      const parsedFloor = guaranteedFloor.trim() === "" ? Number.NaN : Number(guaranteedFloor);
      if (requiresGuaranteedFloor && (!Number.isFinite(parsedFloor) || parsedFloor < 0)) {
        throw new Error("Informe o piso garantido aprovado para MEI.");
      }
      const idempotencyKey = compKey || globalThis.crypto.randomUUID();
      if (!compKey) setCompKey(idempotencyKey);
      return configureEvaFinanceWeeklyCompensation({
        empresaId,
        businessUnitId,
        employmentType: compType,
        effectiveFrom: compEffectiveFrom,
        sourceReference: compSource.trim(),
        tiers,
        guaranteedFloorCents: requiresGuaranteedFloor ? Math.round(parsedFloor * 100) : null,
        guaranteedFloorPeriod: requiresGuaranteedFloor ? guaranteedFloorPeriod : null,
        reason: compReason.trim(),
        idempotencyKey,
      });
    },
    onSuccess: () => {
      setCompKey("");
      refreshWeekly();
    },
  });
  const refreshWeekly = () => queryClient.invalidateQueries({ queryKey: weeklyKey });
  const transition = useMutation({
    mutationFn: (status: "SOFT_CLOSED" | "LOCKED" | "REOPENED") => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      if (!reason.trim()) throw new Error("Motivo obrigatório.");
      return transitionEvaFinancePeriod({
        empresaId,
        periodMonth: period,
        targetStatus: status,
        reason: reason.trim(),
      });
    },
  });
  const submit = useMutation({
    mutationFn: () => {
      if (!empresaId || !weekReason.trim())
        throw new Error("Empresa e motivo do envio são obrigatórios.");
      return submitEvaFinanceWeeklyClose({
        empresaId,
        businessUnitId: businessUnitId || null,
        weekStart,
        reason: weekReason.trim(),
      });
    },
    onSuccess: refreshWeekly,
  });
  const validate = useMutation({
    mutationFn: () => {
      if (!empresaId || !weekReason.trim())
        throw new Error("Empresa e motivo da validação são obrigatórios.");
      return validateEvaFinanceWeeklyClose({
        empresaId,
        businessUnitId: businessUnitId || null,
        weekStart,
        reason: weekReason.trim(),
      });
    },
    onSuccess: refreshWeekly,
  });
  const publishCalendar = useMutation({
    mutationFn: () => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      if (!calendarSource.trim() || !calendarReason.trim())
        throw new Error("Fonte oficial e motivo são obrigatórios.");
      let holidays: Array<{ date: string; name: string }>;
      try {
        const parsed: unknown = JSON.parse(holidaysText || "[]");
        if (
          !Array.isArray(parsed) ||
          parsed.some(
            (item) => !item || typeof item.date !== "string" || typeof item.name !== "string",
          )
        ) {
          throw new Error("Formato inválido");
        }
        holidays = parsed as Array<{ date: string; name: string }>;
      } catch {
        throw new Error(
          'Feriados devem estar em JSON no formato [{"date":"AAAA-MM-DD","name":"Nome"}].',
        );
      }
      const idempotencyKey = calendarIdempotencyKey || globalThis.crypto.randomUUID();
      if (!calendarIdempotencyKey) setCalendarIdempotencyKey(idempotencyKey);
      return publishEvaFinanceBusinessCalendar({
        empresaId,
        businessUnitId: businessUnitId || null,
        calendarYear,
        jurisdictionCode: jurisdictionCode.trim(),
        timezoneName: timezone.trim(),
        sourceReference: calendarSource.trim(),
        holidays,
        reason: calendarReason.trim(),
        idempotencyKey,
      });
    },
    onSuccess: () => {
      setCalendarIdempotencyKey("");
      refreshWeekly();
    },
  });

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Financeiro"
        title="Fechamento mensal"
        description="Controle do período financeiro. Fechar ou travar o período muda só o estado dele; cada mudança fica registrada no histórico."
      />
      <GlassCard className="space-y-4 p-5">
        <div className="grid gap-3 md:grid-cols-2">
          <Input type="date" value={period} onChange={(event) => setPeriod(event.target.value)} />
          <Textarea
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Motivo, evidência e referência da decisão"
          />
        </div>
        {transition.error ? (
          <p className="text-sm text-destructive">
            {describeError(transition.error, "Falha na transição.")}
          </p>
        ) : null}
        <div className="flex flex-wrap gap-2">
          <Button
            variant="outline"
            disabled={transition.isPending}
            onClick={() => transition.mutate("SOFT_CLOSED")}
          >
            Fechar parcialmente
          </Button>
          <Button disabled={transition.isPending} onClick={() => transition.mutate("LOCKED")}>
            <LockKeyhole className="mr-2 size-4" />
            Travar período
          </Button>
          <Button
            variant="outline"
            disabled={transition.isPending}
            onClick={() => transition.mutate("REOPENED")}
          >
            Reabrir
          </Button>
        </div>
        <SurfaceHint
          title="Os lançamentos continuam nas telas próprias"
          description="Esta tela controla apenas o estado do período; pagamentos, recebíveis e lançamentos continuam em suas autoridades próprias."
        />
      </GlassCard>
      <GlassCard className="space-y-4 p-5">
        <div>
          <h2 className="text-lg font-semibold">Fechamento semanal de vendas</h2>
          <p className="text-sm text-muted-foreground">
            Envio na segunda-feira, referente à semana de segunda a domingo; validação até a
            quarta-feira seguinte. O último ciclo respeita o corte anterior ao quinto dia útil.
          </p>
        </div>
        <div className="grid gap-3 md:grid-cols-2">
          <select
            aria-label="Franquia / unidade financeira"
            className="rounded-md border bg-background px-3 py-2"
            value={businessUnitId}
            onChange={(event) => setBusinessUnitId(event.target.value)}
          >
            <option value="">Todas as unidades da empresa</option>
            {(businessUnits.data?.units ?? [])
              .filter((unit) => unit.id && unit.name)
              .map((unit) => (
                <option key={unit.id} value={unit.id}>
                  {unit.name}
                </option>
              ))}
          </select>
          <Input
            aria-label="Início da semana"
            type="date"
            value={weekStart}
            onChange={(event) => setWeekStart(event.target.value)}
          />
          <Textarea
            aria-label="Motivo do fechamento semanal"
            value={weekReason}
            onChange={(event) => setWeekReason(event.target.value)}
            placeholder="Motivo e referência do fechamento"
          />
        </div>
        {weekly.isLoading ? (
          <p className="text-sm text-muted-foreground">Carregando cronograma…</p>
        ) : null}
        {weekly.error ? (
          <p className="text-sm text-destructive">
            {describeError(weekly.error, "Falha ao carregar o cronograma.")}
          </p>
        ) : null}
        {weekly.data ? (
          <div className="space-y-2 rounded-md border p-3 text-sm">
            <p>
              Período:{" "}
              {formatPeriodBR(weekly.data.schedule.weekStart, weekly.data.schedule.weekEnd)}
            </p>
            <p>
              Envio previsto:{" "}
              {weekly.data.schedule.submissionEffectiveDate
                ? formatDateBR(weekly.data.schedule.submissionEffectiveDate)
                : "indisponível"}{" "}
              · validação:{" "}
              {weekly.data.schedule.validationEffectiveDate
                ? formatDateBR(weekly.data.schedule.validationEffectiveDate)
                : "indisponível"}
            </p>
            {weekly.data.schedule.lastWeeklyCycleOfMonth ? (
              <p>
                Último ciclo do mês: corte{" "}
                {weekly.data.schedule.finalCloseCutoffDate ?? "indisponível"}; 5º dia útil{" "}
                {weekly.data.schedule.fifthBusinessDay ?? "indisponível"}.
              </p>
            ) : null}
            <p>
              Estado do calendário:{" "}
              {CALENDAR_STATUS_LABELS[weekly.data.schedule.calendarStatus] ??
                weekly.data.schedule.calendarStatus}
              {weekly.data.schedule.blockedReason ? ` — ${weekly.data.schedule.blockedReason}` : ""}
            </p>
            <p>
              Recebíveis conciliados: {weekly.data.receiptCount} · bases pendentes:{" "}
              {weekly.data.pendingBasisCount}
            </p>
            <p>
              Projeção de comissão:{" "}
              {formatMoneyCents(Number(weekly.data.commissionProjectionCents ?? 0))} · salário fixo
              CLT no último ciclo: {formatMoneyCents(Number(weekly.data.fixedSalaryCents ?? 0))}
            </p>
            <p>
              Base suspensa por cancelamento:{" "}
              {formatMoneyCents(Number(weekly.data.suspendedCommissionBasisCents ?? 0))}. Projeção
              sem lançamento ou pagamento.
            </p>
            {weekly.data.pendingBasis.map((item) => (
              <p key={`${item.sellerUserId ?? "seller"}-${item.employmentType ?? "unknown"}`}>
                Projeção {item.employmentType ?? "sem regime"} · receita recebida{" "}
                {formatMoneyCents(item.revenueCents ?? 0)} · comissão{" "}
                {formatMoneyCents(item.commissionCents ?? 0)} ·{" "}
                {!item.status || item.status === "projection_only" ? "só projeção" : item.status}.
              </p>
            ))}
            {weekly.data.schedule.calendarVersions.map((calendar) => (
              <p key={`${calendar.year}-${calendar.version}`}>
                Calendário {calendar.year} v{calendar.version} · {calendar.jurisdictionCode} ·{" "}
                {calendar.timezone} · {calendar.sourceReference}
              </p>
            ))}
            {weekly.data.submission ? (
              <p>
                Submissão: {weekly.data.submission.status} · enviada{" "}
                {weekly.data.submission.week_start} a {weekly.data.submission.week_end}
              </p>
            ) : (
              <p>Semana ainda não enviada.</p>
            )}
          </div>
        ) : null}
        <div className="flex flex-wrap gap-2">
          <Button
            variant="outline"
            disabled={
              submit.isPending || !weekly.data || weekly.data.schedule.calendarStatus !== "ready"
            }
            onClick={() => submit.mutate()}
          >
            Enviar semana ao Financeiro
          </Button>
          <Button
            disabled={
              validate.isPending ||
              !weekly.data ||
              weekly.data.schedule.calendarStatus !== "ready" ||
              weekly.data.submission?.status !== "submitted"
            }
            onClick={() => validate.mutate()}
          >
            Validar semana (diretoria)
          </Button>
        </div>
        {submit.error || validate.error ? (
          <p className="text-sm text-destructive">
            {(submit.error ?? validate.error) instanceof Error
              ? (submit.error ?? validate.error)?.message
              : "Falha no fechamento semanal."}
          </p>
        ) : null}
        <details className="rounded-md border p-3">
          <summary className="cursor-pointer font-medium">Configurar calendário oficial</summary>
          <div className="mt-3 grid gap-3 md:grid-cols-2">
            <Input
              aria-label="Ano do calendário"
              type="number"
              min="2000"
              max="2200"
              value={calendarYear}
              onChange={(event) => setCalendarYear(Number(event.target.value))}
            />
            <Input
              aria-label="Jurisdição do calendário"
              value={jurisdictionCode}
              onChange={(event) => setJurisdictionCode(event.target.value)}
            />
            <Input
              aria-label="Fuso horário do calendário"
              value={timezone}
              onChange={(event) => setTimezone(event.target.value)}
            />
            <Input
              aria-label="Fonte oficial do calendário"
              value={calendarSource}
              onChange={(event) => setCalendarSource(event.target.value)}
              placeholder="Referência oficial verificável"
            />
            <Textarea
              aria-label="Feriados oficiais"
              className="md:col-span-2"
              value={holidaysText}
              onChange={(event) => setHolidaysText(event.target.value)}
              placeholder='[{"date":"AAAA-MM-DD","name":"Feriado"}]'
            />
            <Textarea
              aria-label="Motivo da publicação do calendário"
              className="md:col-span-2"
              value={calendarReason}
              onChange={(event) => setCalendarReason(event.target.value)}
              placeholder="Justificativa e aprovação"
            />
            <Button
              className="md:col-span-2"
              disabled={publishCalendar.isPending}
              onClick={() => publishCalendar.mutate()}
            >
              Publicar versão do calendário
            </Button>
          </div>
          {publishCalendar.error ? (
            <p className="mt-2 text-sm text-destructive">
              {describeError(publishCalendar.error, "Falha ao publicar calendário.")}
            </p>
          ) : null}
        </details>
        <details className="rounded-md border p-3">
          <summary className="cursor-pointer font-medium">
            Configurar comissão versionada da franquia
          </summary>
          <p className="mt-2 text-sm text-muted-foreground">
            CLT: 0% até R$ 5.000, 70% na faixa de R$ 5.000–10.000, 80% na faixa de R$ 10.000–20.000
            e 100% acima. PJ não tem piso; o piso aprovado aplica-se apenas a MEI. As faixas ficam
            versionadas por unidade. Requer diretoria. Valores são apenas projeções.
          </p>
          <div className="mt-3 grid gap-3 md:grid-cols-2">
            <select
              aria-label="Regime de comissão"
              className="rounded-md border bg-background px-3 py-2"
              value={compType}
              onChange={(event) => setCompType(event.target.value as "CLT" | "PJ" | "MEI")}
            >
              <option value="CLT">CLT</option>
              <option value="PJ">PJ</option>
              <option value="MEI">MEI</option>
            </select>
            <Input
              aria-label="Vigência da regra"
              type="date"
              value={compEffectiveFrom}
              onChange={(event) => setCompEffectiveFrom(event.target.value)}
            />
            <Input
              aria-label="Fonte aprovada da regra"
              value={compSource}
              onChange={(event) => setCompSource(event.target.value)}
              placeholder="Fonte aprovada"
            />
            <Input
              aria-label={`Piso garantido ${compType} em reais`}
              type="number"
              min="0"
              step="0.01"
              value={guaranteedFloor}
              onChange={(event) => setGuaranteedFloor(event.target.value)}
              disabled={compType !== "MEI"}
              placeholder="Piso garantido em R$"
            />
            <select
              aria-label={`Período do piso ${compType}`}
              className="rounded-md border bg-background px-3 py-2"
              value={guaranteedFloorPeriod}
              onChange={(event) => setGuaranteedFloorPeriod(event.target.value as "week" | "month")}
              disabled={compType !== "MEI"}
            >
              <option value="month">Mensal</option>
              <option value="week">Semanal</option>
            </select>
            <Textarea
              aria-label="Faixas e percentuais"
              className="md:col-span-2"
              value={compTiersText}
              onChange={(event) => setCompTiersText(event.target.value)}
            />
            <Textarea
              aria-label="Motivo da versão de comissão"
              className="md:col-span-2"
              value={compReason}
              onChange={(event) => setCompReason(event.target.value)}
              placeholder="Motivo e aprovação da diretoria"
            />
            <Button
              className="md:col-span-2"
              disabled={
                configureCompensation.isPending ||
                !businessUnitId ||
                (compType === "MEI" &&
                  (guaranteedFloor.trim() === "" ||
                    !Number.isFinite(Number(guaranteedFloor)) ||
                    Number(guaranteedFloor) < 0))
              }
              onClick={() => configureCompensation.mutate()}
            >
              Publicar configuração da unidade
            </Button>
          </div>
          {configureCompensation.error ? (
            <p className="mt-2 text-sm text-destructive">
              {describeError(configureCompensation.error, "Falha ao configurar comissão.")}
            </p>
          ) : null}
        </details>
        <SurfaceHint
          title="Sem efeito financeiro externo"
          description="O fechamento registra envios, validações e histórico. Não inicia pagamentos. A participação de franquia de 30% está fora de operação até a NF emitida e reconciliada pela MobiMedical e o custo real LSX por vida serem verificados; aprovação e liberação permanecem bloqueadas."
        />
      </GlassCard>
      <OperatingWorkspacePage
        config={{
          workspace: "finance.close",
          title: "Evidências do fechamento",
          description: "Checklist, ações e histórico associados ao fechamento.",
          createCommandType: "finance.close-note.upsert",
          aggregateType: "finance.close-note",
          createLabel: "Nova evidência",
          supportsDueDate: true,
        }}
      />
    </div>
  );
}

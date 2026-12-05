import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import Papa from "papaparse";
import { RefreshCw, Upload } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Skeleton } from "@/components/ui/skeleton";
import {
  describeBaseError,
  fetchBasePanel,
  importBaseRows,
  type BaseImportSummary,
  type BasePanelResponse,
} from "@/lib/eva/campaigns/lead-base-client";
import {
  BAND_LABEL,
  BASE_IMPORT_FIELDS,
  BASE_IMPORT_MAX_ROWS,
  CHIP_STATE_LABEL,
  EXIT_LABEL,
  SOURCE_LABEL,
  applyMapping,
  chipErrorLabel,
  guessMapping,
  rejectedSummary,
  type BaseImportMapping,
  type BaseImportField,
} from "@/lib/eva/lead-vault/base-import-mapping";

/**
 * Painel do cartão "Base de Leads" (Integrações): por fonte e faixa, quantos estão na base, quantos
 * foram validados no WhatsApp, quantos têm WhatsApp, foram disparados, responderam e compraram;
 * ritmo atual e saúde dos chips de checagem; e o importador de planilhas novas.
 * Só a Diretoria vê. Telefone nunca chega aqui: o servidor devolve só contagens.
 */

const n = (value: number) => value.toLocaleString("pt-BR");
const NONE = "__none__";
const BASE_IMPORT_MAX_FILE_BYTES = 25 * 1024 * 1024;

function formatBaseDate(value: string | null | undefined) {
  if (!value) return null;
  const [y, m, d] = value.split("-");
  return y && m && d ? `${d}/${m}/${y}` : null;
}

function formatBaseUpdatedAt(value: string | null | undefined) {
  if (!value) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? null
    : date.toLocaleString("pt-BR", {
        timeZone: "America/Sao_Paulo",
        dateStyle: "short",
        timeStyle: "short",
      });
}

function Metric({ label, value }: { label: string; value: number }) {
  return (
    <div className="min-w-0">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="text-lg font-semibold tabular-nums">{n(value)}</p>
    </div>
  );
}

export function LeadBaseValidationPanel({ empresaId }: { empresaId: string }) {
  const query = useQuery<BasePanelResponse>({
    queryKey: ["eva", "lead-base-panel", empresaId],
    queryFn: () => fetchBasePanel(empresaId),
    refetchInterval: 60_000,
    retry: false,
  });
  const data = query.data;
  const stats = data?.stats ?? null;
  const funnel = new Map((data?.funnel ?? []).map((row) => [`${row.origin}/${row.band}`, row]));
  const jobOn = stats?.job.alive === true;
  const badge = !data
    ? { label: query.isError ? "Não verificado" : "Lendo…", tone: "neutral" as const }
    : !data.enabled
      ? { label: "Base não ligada", tone: "warning" as const }
      : jobOn
        ? { label: "Validação ligada", tone: "success" as const }
        : { label: "Validação desligada", tone: "warning" as const };
  const ifoodDate = formatBaseDate(stats?.ifoodBaseDate);
  const lastUpdatedAt = formatBaseUpdatedAt(stats?.lastUpdatedAt);

  return (
    <GlassCard className="space-y-5 p-5" as="section">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="text-base font-semibold" data-testid="lead-base-validation">
            Base organizada e validada
          </h3>
          <p className="mt-1 text-sm text-muted-foreground">
            Só entra na fila de disparo quem tem WhatsApp confirmado. A Receita é a fonte mais
            recente; o iFood é só uma marca.
          </p>
        </div>
        <StatusBadge tone={badge.tone}>{badge.label}</StatusBadge>
      </div>

      {data?.enabled ? (
        <p className="text-xs text-muted-foreground" data-testid="lead-base-last-updated">
          Última atualização da base: {lastUpdatedAt ?? "indisponível"} (horário de Brasília).
        </p>
      ) : null}

      {query.isLoading ? (
        <div className="space-y-2" aria-busy="true">
          <Skeleton className="h-16 w-full" />
          <Skeleton className="h-16 w-full" />
        </div>
      ) : query.isError ? (
        <div className="space-y-3">
          <p role="alert" className="text-sm text-destructive">
            {describeBaseError(query.error)}
          </p>
          <Button variant="outline" className="min-h-11" onClick={() => void query.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : data && !data.enabled ? (
        <p className="text-sm text-muted-foreground">
          A Base de Leads ainda não está ligada neste ambiente. Quando a equipe técnica ligar, os
          números aparecem aqui.
        </p>
      ) : stats ? (
        <>
          {stats.groups.length === 0 ? (
            <p className="text-sm text-muted-foreground">
              A base ainda está vazia. Importe uma planilha ou ligue a validação para começar a
              organizar as fichas.
            </p>
          ) : (
            <ul className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
              {stats.groups.map((group) => {
                const row = funnel.get(`${group.source}/${group.band}`);
                return (
                  <li
                    key={`${group.source}/${group.band}`}
                    className="rounded-xl border border-border/70 p-4"
                  >
                    <p className="text-sm font-medium">
                      {SOURCE_LABEL[group.source] ?? group.source}
                    </p>
                    <p className="text-xs text-muted-foreground">
                      {BAND_LABEL[group.band] ?? group.band}
                    </p>
                    <div className="mt-3 grid grid-cols-3 gap-3">
                      <Metric label="Na base" value={group.total} />
                      <Metric label="Validados" value={group.validated} />
                      <Metric label="Com WhatsApp" value={group.valid} />
                      <Metric label="Disparados" value={row?.dispatched ?? group.dispatched} />
                      <Metric label="Responderam" value={row?.replied ?? 0} />
                      <Metric label="Compraram" value={row?.bought ?? 0} />
                    </div>
                  </li>
                );
              })}
            </ul>
          )}

          <div className="grid gap-3 sm:grid-cols-2">
            <div className="rounded-xl border border-border/70 p-4">
              <p className="text-sm font-medium">Ritmo da validação</p>
              <p className="mt-1 text-2xl font-semibold tabular-nums">
                {jobOn ? n(stats.job.ratePerMin) : 0}
                <span className="ml-1 text-sm font-normal text-muted-foreground">
                  números por minuto
                </span>
              </p>
              <p className="mt-1 text-xs text-muted-foreground">
                {n(stats.job.waitingToCheck)} esperando validação
                {jobOn ? "" : ". A rotina está desligada."}
              </p>
            </div>
            <div className="rounded-xl border border-border/70 p-4">
              <p className="text-sm font-medium">Chips de checagem</p>
              {stats.chips.length === 0 ? (
                <p className="mt-1 text-sm text-muted-foreground">
                  Nenhum chip de checagem configurado.
                </p>
              ) : (
                <ul className="mt-2 space-y-2">
                  {stats.chips.map((chip) => (
                    <li key={chip.id} className="flex items-start justify-between gap-3 text-sm">
                      <span className="min-w-0">
                        <span className="block truncate font-medium">{chip.label}</span>
                        <span className="block text-xs text-muted-foreground">
                          {chip.state === "ativo"
                            ? `${n(chip.ratePerMin)} por minuto (teto ${n(chip.ceilingPerMin)}) · ${n(chip.checkedToday)} hoje`
                            : chipErrorLabel(chip.lastError) || "Sem checagem agora"}
                        </span>
                      </span>
                      <StatusBadge
                        tone={
                          chip.state === "ativo"
                            ? "success"
                            : chip.state === "desconectado"
                              ? "danger"
                              : "warning"
                        }
                      >
                        {CHIP_STATE_LABEL[chip.state] ?? chip.state}
                      </StatusBadge>
                    </li>
                  ))}
                </ul>
              )}
            </div>
          </div>

          {(stats.exits ?? []).length > 0 ? (
            <p className="text-sm text-muted-foreground">
              Saíram da lista:{" "}
              {(stats.exits ?? [])
                .map((e) => `${n(e.count)} ${EXIT_LABEL[e.reason] ?? "saíram"}`)
                .join(", ")}
              . Quem sai não entra mais na fila.
            </p>
          ) : null}

          {ifoodDate ? (
            <p className="text-xs text-muted-foreground">
              Base do iFood de {ifoodDate}: está desatualizada, então o iFood só vale como P1 quando
              o CNPJ está ativo na Receita e o WhatsApp foi validado. Sem isso, cai para P3.
            </p>
          ) : null}
        </>
      ) : null}

      <div className="flex flex-wrap gap-2">
        <Button
          variant="outline"
          className="min-h-11"
          disabled={query.isFetching}
          onClick={() => void query.refetch()}
        >
          <RefreshCw className={query.isFetching ? "animate-spin" : undefined} aria-hidden="true" />
          Atualizar
        </Button>
      </div>

      {data?.enabled ? (
        <LeadBaseImporter empresaId={empresaId} onDone={() => void query.refetch()} />
      ) : null}
    </GlassCard>
  );
}

// ---------------------------------------------------------------- importador

type Parsed = { fileName: string; headers: string[]; rows: Array<Record<string, unknown>> };

function LeadBaseImporter({ empresaId, onDone }: { empresaId: string; onDone: () => void }) {
  const input = useRef<HTMLInputElement>(null);
  const [parsed, setParsed] = useState<Parsed | null>(null);
  const [mapping, setMapping] = useState<BaseImportMapping>({});
  const [busy, setBusy] = useState(false);
  const [progress, setProgress] = useState<string | null>(null);
  const [result, setResult] = useState<BaseImportSummary | null>(null);
  const [error, setError] = useState<string | null>(null);

  const accept = (rows: Array<Record<string, unknown>>, fileName: string) => {
    setResult(null);
    setError(null);
    if (rows.length === 0) {
      setParsed(null);
      setError("A planilha está vazia.");
      return;
    }
    if (rows.length > BASE_IMPORT_MAX_ROWS) {
      setParsed(null);
      setError(`A planilha passa de ${n(BASE_IMPORT_MAX_ROWS)} linhas. Divida em partes.`);
      return;
    }
    const headers = Object.keys(rows[0] ?? {});
    setParsed({ fileName, headers, rows });
    setMapping(guessMapping(headers));
  };

  const onFile = (file: File | undefined) => {
    if (!file) return;
    const unreadable = () => {
      setParsed(null);
      setResult(null);
      setError("Não foi possível ler a planilha. Confira se o arquivo não está corrompido.");
    };
    if (file.size > BASE_IMPORT_MAX_FILE_BYTES) {
      setParsed(null);
      setResult(null);
      setError("O arquivo passa de 25 MB. Divida a planilha em partes.");
      return;
    }
    const ext = file.name.split(".").pop()?.toLowerCase();
    if (ext === "csv") {
      Papa.parse<Record<string, unknown>>(file, {
        header: true,
        skipEmptyLines: true,
        complete: (out) => accept(out.data, file.name),
        error: unreadable,
      });
    } else if (ext === "xls" || ext === "xlsx") {
      const reader = new FileReader();
      reader.onload = async (event) => {
        try {
          // xlsx é pesado: só baixa quando alguém sobe uma planilha XLS/XLSX.
          const XLSX = await import("xlsx");
          const workbook = XLSX.read(event.target?.result, { type: "binary" });
          const sheet = workbook.Sheets[workbook.SheetNames[0]];
          accept(XLSX.utils.sheet_to_json(sheet) as Array<Record<string, unknown>>, file.name);
        } catch {
          unreadable();
        }
      };
      reader.onerror = unreadable;
      reader.readAsBinaryString(file);
    } else {
      setError("Use uma planilha CSV ou Excel (XLS, XLSX).");
    }
  };

  const mapped = parsed ? applyMapping(parsed.rows, mapping) : null;
  const canImport = Boolean(mapping.telefone && mapped && mapped.rows.length > 0 && !busy);

  const run = async () => {
    if (!parsed || !mapped) return;
    setBusy(true);
    setError(null);
    try {
      const summary = await importBaseRows({
        empresaId,
        lote: parsed.fileName.replace(/\.[^.]+$/, ""),
        rows: mapped.rows,
        onProgress: ({ sent, total }) => setProgress(`${n(sent)} de ${n(total)} linhas enviadas`),
      });
      setResult(summary);
      setParsed(null);
      onDone();
    } catch (failure) {
      setError(describeBaseError(failure));
    } finally {
      setBusy(false);
      setProgress(null);
    }
  };

  return (
    <div className="space-y-4 border-t border-border/55 pt-5">
      <div>
        <h4 className="text-sm font-semibold">Importar uma base nova</h4>
        <p className="mt-1 text-sm text-muted-foreground">
          Planilha CSV ou Excel. Você escolhe qual coluna é cada informação; repetidos são juntados
          por celular e CNPJ, e a faixa é definida depois da validação do WhatsApp.
        </p>
      </div>
      <input
        ref={input}
        type="file"
        accept=".csv,.xls,.xlsx"
        className="sr-only"
        aria-label="Escolher a planilha da base nova"
        onChange={(event) => {
          onFile(event.target.files?.[0]);
          event.target.value = "";
        }}
      />
      <Button
        variant="outline"
        className="min-h-11"
        disabled={busy}
        onClick={() => input.current?.click()}
      >
        <Upload aria-hidden="true" />
        Escolher a planilha
      </Button>

      {parsed ? (
        <div className="space-y-4">
          <p className="text-sm">
            <strong>{parsed.fileName}</strong>: {n(parsed.rows.length)} linhas.
          </p>
          <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
            {BASE_IMPORT_FIELDS.map((field) => (
              <div key={field.key} className="space-y-2">
                <Label>
                  {field.label}
                  {field.required ? " (obrigatório)" : ""}
                </Label>
                <Select
                  value={mapping[field.key] ?? NONE}
                  onValueChange={(value) =>
                    setMapping((current) => {
                      const next = { ...current } as BaseImportMapping;
                      if (value === NONE) delete next[field.key as BaseImportField];
                      else next[field.key as BaseImportField] = value;
                      return next;
                    })
                  }
                >
                  <SelectTrigger aria-label={`Coluna de ${field.label}`}>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value={NONE}>Não usar</SelectItem>
                    {parsed.headers.map((header) => (
                      <SelectItem key={header} value={header}>
                        {header}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
            ))}
          </div>
          {mapped ? (
            <p className="text-sm text-muted-foreground">
              {n(mapped.rows.length)} linhas com celular serão enviadas
              {mapped.withoutPhone > 0
                ? `; ${n(mapped.withoutPhone)} sem celular ficam de fora`
                : ""}
              .
            </p>
          ) : null}
          <div className="flex flex-wrap items-center gap-3">
            <Button className="min-h-11" disabled={!canImport} onClick={() => void run()}>
              {busy ? "Importando…" : "Importar para a base"}
            </Button>
            {progress ? (
              <span role="status" className="text-sm text-muted-foreground">
                {progress}
              </span>
            ) : null}
          </div>
        </div>
      ) : null}

      {result ? (
        <div role="status" className="rounded-xl border border-border/70 p-4 text-sm">
          <p>
            <strong>{n(result.inserted)}</strong> fichas novas e <strong>{n(result.merged)}</strong>{" "}
            juntadas com fichas que já existiam.
          </p>
          {rejectedSummary(result.rejected) ? (
            <p className="mt-1 text-muted-foreground">
              Ficaram de fora: {rejectedSummary(result.rejected)}.
            </p>
          ) : null}
          <p className="mt-1 text-muted-foreground">
            Agora elas esperam a validação do WhatsApp para ganhar faixa.
          </p>
        </div>
      ) : null}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

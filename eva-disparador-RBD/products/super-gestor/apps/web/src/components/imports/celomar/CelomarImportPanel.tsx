import { useMemo, useState, type ChangeEvent } from "react";
import { CheckCircle2, Download, FileSpreadsheet, Play, Upload } from "lucide-react";
import { Badge, Button, Card, EmptyState } from "../../ui";
import { DataTable } from "../../DataTable";
import {
  importCelomarAgreements,
  type CelomarAgreementResult,
  type CelomarImportOutcome,
  type CelomarImportProgress,
} from "./api";
import { formatCents, formatDateBr } from "./parsers";
import { celomarFileSpecs } from "./spec";
import { templateDownloadUrl } from "./templates";
import {
  celomarFileKinds,
  type AgreementSituation,
  type CelomarAgreementPreview,
  type CelomarDryRunReport,
  type CelomarFileKind,
  type CelomarFiles,
  type ImportIssue,
} from "./types";
import { runCelomarDryRun } from "./validate";

const MAX_ISSUES_SHOWN = 300;

const situationLabels: Record<
  AgreementSituation,
  { label: string; tone: "success" | "warning" | "danger" | "info" | "neutral" }
> = {
  EM_DIA: { label: "Em dia", tone: "success" },
  EM_ATRASO: { label: "Em atraso", tone: "danger" },
  QUITADO: { label: "Quitado", tone: "info" },
  ENCERRADO: { label: "Encerrado", tone: "neutral" },
  SEM_CRONOGRAMA: { label: "Sem parcelas", tone: "neutral" },
};

const resultLabels: Record<
  CelomarAgreementResult["status"],
  { label: string; tone: "success" | "warning" | "danger" | "info" }
> = {
  IMPORTED: { label: "Importado", tone: "success" },
  ALREADY_IMPORTED: { label: "Já importado", tone: "info" },
  CONFLICT: { label: "Conflito", tone: "warning" },
  FAILED: { label: "Falhou", tone: "danger" },
};

function issueKey(issue: ImportIssue, index: number) {
  return `${issue.file}-${issue.line}-${index}`;
}

export interface CelomarImportPanelProps {
  tenantSlug: string;
  /** Data de referência da simulação (ISO); padrão: hoje. Usado em testes. */
  today?: string;
}

export function CelomarImportPanel({ tenantSlug, today }: CelomarImportPanelProps) {
  const [files, setFiles] = useState<CelomarFiles>({});
  const [fileNames, setFileNames] = useState<Partial<Record<CelomarFileKind, string>>>({});
  const [report, setReport] = useState<CelomarDryRunReport | null>(null);
  const [acknowledged, setAcknowledged] = useState(false);
  const [progress, setProgress] = useState<CelomarImportProgress | null>(null);
  const [outcome, setOutcome] = useState<CelomarImportOutcome | null>(null);
  const [error, setError] = useState<string | null>(null);
  const importing = progress !== null && outcome === null && error === null;

  const hasFiles = celomarFileKinds.some((kind) => files[kind] !== undefined);

  function resetResults() {
    setReport(null);
    setAcknowledged(false);
    setProgress(null);
    setOutcome(null);
    setError(null);
  }

  async function handleFile(kind: CelomarFileKind, event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0];
    resetResults();
    if (!file) {
      setFiles((current) => ({ ...current, [kind]: undefined }));
      setFileNames((current) => ({ ...current, [kind]: undefined }));
      return;
    }
    const content = await file.text();
    setFiles((current) => ({ ...current, [kind]: content }));
    setFileNames((current) => ({ ...current, [kind]: file.name }));
  }

  function simulate() {
    resetResults();
    setReport(runCelomarDryRun(files, today ? { today } : {}));
  }

  async function confirmImport() {
    if (!report) return;
    setError(null);
    setOutcome(null);
    setProgress({ done: 0, total: report.ready.length });
    try {
      const result = await importCelomarAgreements({
        tenantSlug,
        files,
        report,
        onProgress: setProgress,
      });
      setOutcome(result);
    } catch (failure) {
      setError(
        failure instanceof Error ? failure.message : "Não foi possível gravar a importação.",
      );
    }
  }

  const totals = useMemo(() => {
    const ready = report?.agreements.filter((item) => item.ready) ?? [];
    return {
      ready: ready.length,
      installments: ready.reduce((sum, item) => sum + item.installments, 0),
      paid: ready.reduce((sum, item) => sum + item.paidInstallments, 0),
      openCents: ready.reduce((sum, item) => sum + item.openCents, 0),
    };
  }, [report]);

  const needsAcknowledgement = (report?.warningCount ?? 0) > 0;
  const canImport =
    report !== null &&
    report.ready.length > 0 &&
    (!needsAcknowledgement || acknowledged) &&
    !importing &&
    outcome === null;

  return (
    <div className="page-stack" data-testid="celomar-import">
      <Card
        title="Importação Celomar: 1. Modelos e arquivos"
        description="Vendas parceladas e locações em andamento, com as parcelas pagas e em aberto. Baixe os modelos, preencha e envie os arquivos."
      >
        <div className="task-list">
          {celomarFileKinds.map((kind) => {
            const spec = celomarFileSpecs[kind];
            return (
              <div className="task-item" key={kind}>
                <FileSpreadsheet size={18} />
                <div style={{ flex: 1, minWidth: 0 }}>
                  <strong>{spec.title}</strong>
                  <span>
                    {spec.fileName}: {spec.description}
                  </span>
                  <span className="muted">{fileNames[kind] ?? "Nenhum arquivo enviado"}</span>
                </div>
                <div className="inline-actions">
                  <a
                    className="text-link"
                    href={templateDownloadUrl(kind)}
                    download={spec.fileName}
                  >
                    <Download size={15} /> Baixar modelo
                  </a>
                  <label className="button button-secondary">
                    <Upload size={15} /> Enviar CSV
                    <input
                      type="file"
                      accept=".csv,text/csv"
                      aria-label={`Arquivo ${spec.fileName}`}
                      style={{ display: "none" }}
                      onChange={(event) => void handleFile(kind, event)}
                    />
                  </label>
                </div>
              </div>
            );
          })}
        </div>
        <div className="page-actions">
          <p className="muted">A simulação só lê os arquivos. Nada é gravado até a confirmação.</p>
          <Button onClick={simulate} disabled={!hasFiles || importing}>
            <Play size={16} /> Simular importação
          </Button>
        </div>
      </Card>

      {report && (
        <Card
          title="2. Prévia e erros"
          description={`Simulação em ${formatDateBr(report.today)}. Contratos com erro ficam de fora; corrija a planilha e simule de novo.`}
        >
          <div className="metric-grid metric-grid-four">
            <div className="metric-card">
              <span>Contratos prontos</span>
              <strong>
                {totals.ready} de {report.agreements.length}
              </strong>
              <small>
                {totals.installments} parcelas, {totals.paid} pagas
              </small>
            </div>
            <div className="metric-card">
              <span>Em aberto</span>
              <strong>{formatCents(totals.openCents)}</strong>
              <small>vira cobrança pela régua, não na importação</small>
            </div>
            <div className="metric-card">
              <span>Erros</span>
              <strong>{report.errorCount}</strong>
              <small>bloqueiam a linha</small>
            </div>
            <div className="metric-card">
              <span>Alertas</span>
              <strong>{report.warningCount}</strong>
              <small>não bloqueiam</small>
            </div>
          </div>

          {report.issues.length > 0 ? (
            <DataTable
              rows={report.issues
                .slice(0, MAX_ISSUES_SHOWN)
                .map((issue, index) => ({ issue, index }))}
              getKey={({ issue, index }) => issueKey(issue, index)}
              columns={[
                {
                  key: "severity",
                  header: "Tipo",
                  render: ({ issue }) => (
                    <Badge tone={issue.severity === "erro" ? "danger" : "warning"}>
                      {issue.severity === "erro" ? "Erro" : "Alerta"}
                    </Badge>
                  ),
                },
                {
                  key: "file",
                  header: "Arquivo",
                  render: ({ issue }) => celomarFileSpecs[issue.file].fileName,
                },
                { key: "line", header: "Linha", render: ({ issue }) => issue.line },
                { key: "column", header: "Coluna", render: ({ issue }) => issue.column ?? "" },
                {
                  key: "contract",
                  header: "Contrato",
                  render: ({ issue }) => issue.contract ?? "",
                },
                { key: "message", header: "Mensagem", render: ({ issue }) => issue.message },
              ]}
            />
          ) : (
            <div className="notice">
              <CheckCircle2 size={18} />
              <div>
                <strong>Nenhum erro ou alerta</strong>
                <p>Todos os contratos estão prontos para importar.</p>
              </div>
            </div>
          )}
          {report.issues.length > MAX_ISSUES_SHOWN && (
            <p className="muted">
              Mostrando {MAX_ISSUES_SHOWN} de {report.issues.length} mensagens. Corrija estas e
              simule de novo.
            </p>
          )}

          {report.agreements.length > 0 ? (
            <DataTable<CelomarAgreementPreview>
              rows={report.agreements}
              getKey={(row) => row.number}
              columns={[
                { key: "number", header: "Contrato", render: (row) => row.number },
                {
                  key: "kind",
                  header: "Tipo",
                  render: (row) => (row.kind === "VEHICLE_SALE" ? "Venda" : "Locação"),
                },
                { key: "customer", header: "Cliente", render: (row) => row.customerName },
                { key: "vehicle", header: "Veículo", render: (row) => row.vehicleLabel },
                {
                  key: "installments",
                  header: "Parcelas pagas",
                  render: (row) => `${row.paidInstallments} de ${row.installments}`,
                },
                { key: "open", header: "Em aberto", render: (row) => formatCents(row.openCents) },
                {
                  key: "situation",
                  header: "Situação",
                  render: (row) => (
                    <Badge tone={situationLabels[row.situation].tone}>
                      {situationLabels[row.situation].label}
                    </Badge>
                  ),
                },
                {
                  key: "ready",
                  header: "Importação",
                  render: (row) =>
                    row.ready ? (
                      <Badge tone="success">Pronto</Badge>
                    ) : (
                      <Badge tone="danger">
                        {row.errors} {row.errors === 1 ? "erro" : "erros"}
                      </Badge>
                    ),
                },
              ]}
            />
          ) : (
            <EmptyState
              title="Nenhum contrato encontrado"
              description="Envie vendas.csv ou locacoes.csv com ao menos uma linha."
            />
          )}
        </Card>
      )}

      {report && (
        <Card
          title="3. Confirmar"
          description="Grava cliente, veículo, contrato, termos de juros e as parcelas exatamente como vieram. Parcelas pagas entram liquidadas, sem cobrança no gateway. Reenviar não duplica."
        >
          {needsAcknowledgement && (
            <label className="checkbox-row">
              <input
                type="checkbox"
                checked={acknowledged}
                onChange={(event) => setAcknowledged(event.target.checked)}
                disabled={importing || outcome !== null}
              />
              <span>
                Revisei os {report.warningCount} alertas e quero importar os cronogramas como estão.
              </span>
            </label>
          )}
          <div className="page-actions">
            <p className="muted">
              {report.ready.length === 0
                ? "Nenhum contrato pronto: corrija os erros e simule de novo."
                : `${report.ready.length} contratos serão gravados${
                    report.agreements.length > report.ready.length
                      ? `; ${report.agreements.length - report.ready.length} com erro ficam de fora`
                      : ""
                  }.`}
            </p>
            <Button onClick={() => void confirmImport()} disabled={!canImport}>
              <Upload size={16} /> Importar {report.ready.length} contratos
            </Button>
          </div>
          {progress && !outcome && !error && (
            <p role="status">
              Gravando {Math.min(progress.done + 1, progress.total)} de {progress.total}
              {progress.current ? ` (${progress.current})` : ""}…
            </p>
          )}
          {error && (
            <div className="notice" role="alert">
              <div>
                <strong>Importação interrompida</strong>
                <p>{error}</p>
              </div>
            </div>
          )}
          {outcome && <ImportOutcome outcome={outcome} />}
        </Card>
      )}
    </div>
  );
}

function ImportOutcome({ outcome }: { outcome: CelomarImportOutcome }) {
  const count = (status: CelomarAgreementResult["status"]) =>
    outcome.results.filter((item) => item.status === status).length;
  return (
    <div className="page-stack" role="status">
      <div className="notice">
        <CheckCircle2 size={18} />
        <div>
          <strong>Importação concluída</strong>
          <p>
            {count("IMPORTED")} importados, {count("ALREADY_IMPORTED")} já existiam,{" "}
            {count("CONFLICT")} em conflito, {count("FAILED")} com falha.
          </p>
        </div>
      </div>
      <DataTable<CelomarAgreementResult>
        rows={outcome.results}
        getKey={(row) => row.number}
        columns={[
          { key: "number", header: "Contrato", render: (row) => row.number },
          {
            key: "status",
            header: "Resultado",
            render: (row) => (
              <Badge tone={resultLabels[row.status].tone}>{resultLabels[row.status].label}</Badge>
            ),
          },
          { key: "message", header: "Detalhe", render: (row) => row.message ?? "" },
        ]}
      />
    </div>
  );
}

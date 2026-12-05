import { useState, type ChangeEvent } from "react";
import {
  AlertTriangle,
  CheckCircle2,
  Download,
  FileSpreadsheet,
  Lock,
  Play,
  Save,
  Upload,
} from "lucide-react";
import { Badge, Button, Card, EmptyState } from "../../ui";
import { DataTable } from "../../DataTable";
import { formatCents, formatDateBr } from "../celomar/parsers";
import { lutoFileSpecs } from "./spec";
import { readCsvFile } from "./readCsvFile";
import { lutoTemplateDownloadUrl } from "./templates";
import {
  lutoFileKinds,
  type LutoContractStatus,
  type LutoDryRunReport,
  type LutoFamilyPreview,
  type LutoFileKind,
  type LutoFiles,
  type LutoImportIssue,
  type LutoParsedPortfolio,
} from "./types";
import { analyzeLutoFiles, issuesToCsv } from "./validate";
import {
  approveAndCommitLutoPortfolio,
  stageLutoPortfolio,
  type LutoImportJob,
  type LutoImportOptions,
} from "./api";

const MAX_ISSUES_SHOWN = 300;

const contractStatusLabels: Record<
  LutoContractStatus,
  { label: string; tone: "success" | "warning" | "neutral" }
> = {
  ATIVO: { label: "Ativo", tone: "success" },
  SUSPENSO: { label: "Suspenso", tone: "warning" },
  CANCELADO: { label: "Cancelado", tone: "neutral" },
};

function issueKey(issue: LutoImportIssue, index: number) {
  return `${issue.file}-${issue.line}-${index}`;
}

function issuesDownloadUrl(issues: LutoImportIssue[]) {
  return `data:text/csv;charset=utf-8,${encodeURIComponent(String.fromCharCode(0xfeff) + issuesToCsv(issues))}`;
}

export interface LutoImportPanelProps {
  /** Data de referência da simulação (ISO); padrão: hoje. Usado em testes. */
  today?: string;
  /** Tenant da gravação. Sem ele, a tela só simula (a gravação fica bloqueada). */
  tenantSlug?: string;
}

/**
 * Simulação da carteira da Luto Cruzeiro do Sul. Lê os arquivos no navegador
 * e mostra erros e prévia. A gravação (H25) só acontece com o tenant, depois
 * da aprovação de um administrador.
 */
export function LutoImportPanel({ today, tenantSlug }: LutoImportPanelProps) {
  const [files, setFiles] = useState<LutoFiles>({});
  const [fileNames, setFileNames] = useState<Partial<Record<LutoFileKind, string>>>({});
  const [fileNotices, setFileNotices] = useState<Partial<Record<LutoFileKind, string>>>({});
  const [report, setReport] = useState<LutoDryRunReport | null>(null);
  // Dados lidos (com CPF): só na memória do navegador, nunca exibidos nem guardados.
  const [portfolio, setPortfolio] = useState<LutoParsedPortfolio | null>(null);
  const [runs, setRuns] = useState(0);

  const hasFiles = lutoFileKinds.some((kind) => files[kind] !== undefined);

  async function handleFile(kind: LutoFileKind, event: ChangeEvent<HTMLInputElement>) {
    const input = event.target;
    const file = input.files?.[0];
    setReport(null);
    setPortfolio(null);
    if (!file) {
      setFiles((current) => ({ ...current, [kind]: undefined }));
      setFileNames((current) => ({ ...current, [kind]: undefined }));
      setFileNotices((current) => ({ ...current, [kind]: undefined }));
      return;
    }
    const { content, notice } = await readCsvFile(file);
    // Limpa a escolha para que reenviar o mesmo arquivo corrigido dispare de novo.
    input.value = "";
    setFiles((current) => ({ ...current, [kind]: content }));
    setFileNames((current) => ({ ...current, [kind]: file.name }));
    setFileNotices((current) => ({ ...current, [kind]: notice }));
  }

  function simulate() {
    const result = analyzeLutoFiles(files, today ? { today } : {});
    setPortfolio(result.portfolio);
    setRuns((current) => current + 1);
    setReport(result.report);
  }

  return (
    <div className="page-stack" data-testid="luto-import">
      <Card
        title="Carteira do plano funerário: 1. Modelos e arquivos"
        description="Famílias, dependentes, planos, contratos, mensalidades e vendedores. Baixe os modelos, preencha e envie os arquivos."
      >
        <div className="task-list">
          {lutoFileKinds.map((kind) => {
            const spec = lutoFileSpecs[kind];
            return (
              <div className="task-item" key={kind}>
                <FileSpreadsheet size={18} />
                <div style={{ flex: 1, minWidth: 0 }}>
                  <strong>
                    {spec.title}
                    {spec.requiredFile ? " (obrigatório)" : ""}
                  </strong>
                  <span>
                    {spec.fileName}: {spec.description}
                  </span>
                  <span className="muted">{fileNames[kind] ?? "Nenhum arquivo enviado"}</span>
                  {fileNotices[kind] && (
                    <span role="status">
                      <AlertTriangle size={14} /> {fileNotices[kind]}
                    </span>
                  )}
                </div>
                <div className="inline-actions">
                  <a
                    className="text-link"
                    href={lutoTemplateDownloadUrl(kind)}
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
          <p className="muted">
            A simulação acontece só neste navegador. Nenhum dado é enviado nem gravado.
          </p>
          <Button onClick={simulate} disabled={!hasFiles}>
            <Play size={16} /> Simular carteira
          </Button>
        </div>
      </Card>

      {report && <LutoReport report={report} />}

      {report && tenantSlug && portfolio && (
        <LutoSaveCard
          key={runs}
          tenantSlug={tenantSlug}
          files={files}
          report={report}
          portfolio={portfolio}
        />
      )}

      {report && !tenantSlug && (
        <Card title="3. Gravação">
          <div className="notice">
            <Lock size={18} />
            <div>
              <strong>Gravação ainda não liberada</strong>
              <p>
                Esta etapa só confere as planilhas. A gravação da carteira será liberada numa
                próxima versão e levará apenas as famílias sem erro.
              </p>
            </div>
          </div>
        </Card>
      )}
    </div>
  );
}

const itemStatusLabels: Record<
  string,
  { label: string; tone: "success" | "warning" | "danger" | "neutral" }
> = {
  NEW: { label: "Nova", tone: "success" },
  ALREADY_IMPORTED: { label: "Já gravada", tone: "neutral" },
  CONFLICT: { label: "Conflito", tone: "danger" },
};

/**
 * Gravação da carteira (H25): preparar no servidor, aprovação de um
 * administrador e gravação em lote. As opções de cobrança começam desligadas.
 */
function LutoSaveCard({
  tenantSlug,
  files,
  report,
  portfolio,
}: {
  tenantSlug: string;
  files: LutoFiles;
  report: LutoDryRunReport;
  portfolio: LutoParsedPortfolio;
}) {
  const [job, setJob] = useState<LutoImportJob | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [confirmed, setConfirmed] = useState(false);
  const [options, setOptions] = useState<LutoImportOptions>({
    createFutureBilling: false,
    releaseOpenInstallments: false,
  });
  const ready = report.totals.readyFamilies;

  async function run(label: string, action: () => Promise<LutoImportJob>) {
    setBusy(label);
    setError(null);
    try {
      setJob(await action());
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Não foi possível concluir.");
    } finally {
      setBusy(null);
    }
  }

  const conflicts = job?.items.filter((item) => item.status === "CONFLICT") ?? [];
  const committed = job?.status === "COMMITTED";

  return (
    <Card
      title="3. Gravação"
      description="Só as famílias prontas vão para o sistema. O CPF vai direto para o servidor, que guarda só o resumo protegido e a cópia cifrada."
    >
      {!job && (
        <div className="page-actions">
          <p className="muted">
            {ready === 0
              ? "Nenhuma família pronta. Corrija os erros e simule de novo."
              : `${ready} ${ready === 1 ? "família pronta" : "famílias prontas"} para gravar. Primeiro o sistema confere com o que já está gravado; nada é criado antes da aprovação.`}
          </p>
          <Button
            onClick={() =>
              void run("Preparando", () =>
                stageLutoPortfolio({ tenantSlug, files, report, portfolio }),
              )
            }
            disabled={ready === 0 || busy !== null}
          >
            <Save size={16} /> Gravar carteira
          </Button>
        </div>
      )}

      {busy && <p role="status">{busy}…</p>}
      {error && (
        <div className="notice" role="alert">
          <AlertTriangle size={18} />
          <div>
            <strong>Não foi possível continuar</strong>
            <p>{error}</p>
          </div>
        </div>
      )}

      {job && (
        <>
          <div className="metric-grid metric-grid-four">
            <div className="metric-card">
              <span>Famílias no lote</span>
              <strong>{job.families}</strong>
              <small>{job.contracts} contratos</small>
            </div>
            <div className="metric-card">
              <span>Conflitos</span>
              <strong>{job.conflicts}</strong>
              <small>param o lote inteiro</small>
            </div>
            <div className="metric-card">
              <span>Situação</span>
              <strong>
                {committed
                  ? "Gravado"
                  : job.status === "ROLLED_BACK"
                    ? "Desfeito"
                    : job.status === "EXPIRED"
                      ? "Expirado (prepare de novo)"
                      : "Aguardando aprovação"}
              </strong>
              <small>lote {job.importJobId.slice(0, 8)}</small>
            </div>
          </div>

          {conflicts.length > 0 && (
            <DataTable
              rows={conflicts}
              getKey={(row) => row.familyCode}
              columns={[
                { key: "family", header: "Família", render: (row) => row.familyCode },
                {
                  key: "status",
                  header: "Situação",
                  render: (row) => (
                    <Badge tone={itemStatusLabels[row.status]?.tone ?? "neutral"}>
                      {itemStatusLabels[row.status]?.label ?? row.status}
                    </Badge>
                  ),
                },
                { key: "message", header: "Motivo", render: (row) => row.messages.join(" ") },
              ]}
            />
          )}

          {job.status === "STAGED" && job.conflicts === 0 && (
            <div className="task-list">
              {job.canApprove === false ? (
                <div className="notice">
                  <Lock size={18} />
                  <div>
                    <strong>Lote preparado</strong>
                    <p>Peça a um administrador da empresa para aprovar e gravar este lote.</p>
                  </div>
                </div>
              ) : (
                <>
                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={options.createFutureBilling}
                      onChange={(event) =>
                        setOptions((current) => ({
                          ...current,
                          createFutureBilling: event.target.checked,
                        }))
                      }
                    />
                    Criar as mensalidades futuras dos planos ativos (começam depois da última
                    mensalidade da planilha)
                  </label>
                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={options.releaseOpenInstallments}
                      onChange={(event) =>
                        setOptions((current) => ({
                          ...current,
                          releaseOpenInstallments: event.target.checked,
                        }))
                      }
                    />
                    Liberar a cobrança das mensalidades em aberto da planilha
                  </label>
                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={confirmed}
                      onChange={(event) => setConfirmed(event.target.checked)}
                    />
                    Conferi a prévia e aprovo a gravação de {job.families}{" "}
                    {job.families === 1 ? "família" : "famílias"}
                  </label>
                  <div className="page-actions">
                    <p className="muted">
                      As mensalidades pagas entram como pagas fora do sistema e nunca são cobradas.
                    </p>
                    <Button
                      onClick={() =>
                        void run("Gravando", () =>
                          approveAndCommitLutoPortfolio({ tenantSlug, job, options }),
                        )
                      }
                      disabled={!confirmed || busy !== null}
                    >
                      <CheckCircle2 size={16} /> Aprovar e gravar
                    </Button>
                  </div>
                </>
              )}
            </div>
          )}

          {committed && (
            <div className="notice" role="status">
              <CheckCircle2 size={18} />
              <div>
                <strong>Carteira gravada</strong>
                <p>
                  {job.summary.familiesImported ?? 0} famílias e{" "}
                  {job.summary.contractsImported ?? 0} contratos gravados;{" "}
                  {job.summary.familiesAlreadyImported ?? 0} famílias já estavam no sistema. Para
                  desfazer, use o número do lote ({job.importJobId}).
                </p>
              </div>
            </div>
          )}
        </>
      )}
    </Card>
  );
}

function LutoReport({ report }: { report: LutoDryRunReport }) {
  const { totals } = report;
  return (
    <Card
      title="2. Prévia e erros"
      description={`Simulação em ${formatDateBr(report.today)}. Famílias com erro ficam de fora; corrija a planilha e simule de novo.`}
    >
      <div className="metric-grid metric-grid-four">
        <div className="metric-card">
          <span>Famílias prontas</span>
          <strong>
            {totals.readyFamilies} de {totals.families}
          </strong>
          <small>
            {totals.lives} vidas, {totals.activeContracts} contratos ativos
          </small>
        </div>
        <div className="metric-card">
          <span>Em aberto</span>
          <strong>{formatCents(totals.openCents)}</strong>
          <small>{formatCents(totals.overdueCents)} já vencido</small>
        </div>
        <div className="metric-card">
          <span>Erros</span>
          <strong>{report.errorCount}</strong>
          <small>bloqueiam a família</small>
        </div>
        <div className="metric-card">
          <span>Alertas</span>
          <strong>{report.warningCount}</strong>
          <small>não bloqueiam</small>
        </div>
      </div>

      {report.fileErrorCount > 0 && (
        <div className="notice" role="alert">
          <AlertTriangle size={18} />
          <div>
            <strong>
              {report.fileErrorCount === 1
                ? "1 erro vale para o arquivo inteiro"
                : `${report.fileErrorCount} erros valem para o arquivo inteiro`}
            </strong>
            <p>
              Falta um arquivo, uma coluna obrigatória ou o arquivo não pôde ser lido. Enquanto isso
              não for corrigido, nenhuma família fica pronta.
            </p>
          </div>
        </div>
      )}

      <DataTable
        rows={lutoFileKinds.map((kind) => ({ kind, summary: report.files[kind] }))}
        getKey={(row) => row.kind}
        columns={[
          { key: "file", header: "Arquivo", render: (row) => lutoFileSpecs[row.kind].fileName },
          {
            key: "received",
            header: "Enviado",
            render: (row) =>
              row.summary.received ? (
                <Badge tone="success">Sim</Badge>
              ) : (
                <Badge tone="neutral">Não</Badge>
              ),
          },
          { key: "rows", header: "Linhas", render: (row) => row.summary.rows },
          {
            key: "errors",
            header: "Linhas com erro",
            render: (row) => row.summary.rowsWithErrors,
          },
        ]}
      />

      {report.issues.length > 0 ? (
        <>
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
                render: ({ issue }) => lutoFileSpecs[issue.file].fileName,
              },
              { key: "line", header: "Linha", render: ({ issue }) => issue.line },
              { key: "column", header: "Coluna", render: ({ issue }) => issue.column ?? "" },
              { key: "family", header: "Família", render: ({ issue }) => issue.family ?? "" },
              { key: "message", header: "Mensagem", render: ({ issue }) => issue.message },
            ]}
          />
          {report.issues.length > MAX_ISSUES_SHOWN && (
            <p className="muted">
              Mostrando {MAX_ISSUES_SHOWN} de {report.issues.length} mensagens. Baixe o relatório
              para ver todas.
            </p>
          )}
          <a
            className="text-link"
            href={issuesDownloadUrl(report.issues)}
            download="relatorio-erros-carteira.csv"
          >
            <Download size={15} /> Baixar relatório de erros e alertas
          </a>
        </>
      ) : (
        <div className="notice">
          <CheckCircle2 size={18} />
          <div>
            <strong>Nenhum erro ou alerta</strong>
            <p>Todas as famílias estão prontas.</p>
          </div>
        </div>
      )}

      {report.families.length > 0 ? (
        <DataTable<LutoFamilyPreview>
          rows={report.families}
          getKey={(row) => row.code}
          columns={[
            { key: "code", header: "Família", render: (row) => row.code },
            {
              key: "holder",
              header: "Titular",
              render: (row) => (
                <>
                  {row.holderName}
                  <br />
                  <span className="muted">{row.holderCpfMasked}</span>
                </>
              ),
            },
            {
              key: "lives",
              header: "Vidas",
              render: (row) =>
                `${row.lives} (${row.dependents} ${row.dependents === 1 ? "dependente" : "dependentes"})`,
            },
            {
              key: "contracts",
              header: "Contrato e plano",
              render: (row) =>
                row.contracts.length === 0
                  ? "Sem contrato"
                  : row.contracts.map((contract) => (
                      <div key={contract.number}>
                        {contract.number}: {contract.planName}{" "}
                        <Badge tone={contractStatusLabels[contract.status].tone}>
                          {contractStatusLabels[contract.status].label}
                        </Badge>
                        {contract.monthlyCents !== undefined && (
                          <span className="muted"> {formatCents(contract.monthlyCents)}/mês</span>
                        )}
                      </div>
                    )),
            },
            {
              key: "seller",
              header: "Vendedor",
              render: (row) =>
                row.contracts
                  .map((contract) => contract.sellerName)
                  .filter(Boolean)
                  .join(", "),
            },
            {
              key: "installments",
              header: "Mensalidades",
              render: (row) =>
                `${row.paidInstallments} pagas, ${row.openInstallments} a vencer, ${row.overdueInstallments} vencidas`,
            },
            { key: "open", header: "Em aberto", render: (row) => formatCents(row.openCents) },
            {
              key: "ready",
              header: "Situação",
              render: (row) =>
                row.ready ? (
                  <Badge tone="success">Pronta</Badge>
                ) : row.errors === 0 ? (
                  <Badge tone="warning">Bloqueada por erro de arquivo</Badge>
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
          title="Nenhuma família encontrada"
          description="Envie titulares.csv com ao menos uma linha preenchida."
        />
      )}
    </Card>
  );
}

import { CheckCircle2, FilePlus2, FileText, Search } from "lucide-react";
import { useEffect, useMemo, useState } from "react";
import { DataTable } from "../components/DataTable";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { useTenantRuntime } from "../config/TenantRuntime";
import { useFlowAgreements } from "../data/flow-data";
import { useContracts, type ContractRow } from "../data/platform-data";
import { env } from "../lib/env";
import { subscribeDemoReset } from "../lib/demo-session";
import {
  agreementKindLabel,
  contractStatusLabel,
  generalStatusLabel,
  originLabel,
} from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { PortfolioContracts } from "../components/portfolio/PortfolioContracts";
import { usePortfolioScope } from "../data/portfolio-data";

export type ContractStage = "RASCUNHO" | "EM REVISÃO" | "APROVADO INTERNAMENTE";
export type ContractDraft = { customer: string; type: string };
export type ContractErrors = Partial<Record<keyof ContractDraft, string>>;

export function contractListState(total: number, visible: number) {
  if (total === 0) return "empty" as const;
  if (visible === 0) return "no-results" as const;
  return "ready" as const;
}

type LocalContract = ContractRow & { stage: ContractStage; versions: string[] };

const emptyDraft: ContractDraft = { customer: "", type: "" };

export function validateContractDraft(draft: ContractDraft): ContractErrors {
  const errors: ContractErrors = {};
  if (draft.customer.trim().length < 3) errors.customer = "Informe o cliente do contrato.";
  if (!draft.type) errors.type = "Selecione o tipo de benefício.";
  return errors;
}

export function advanceContractStage(contract: LocalContract, next: ContractStage): LocalContract {
  const nextVersion = `v${contract.versions.length + 1}`;
  return {
    ...contract,
    status: next,
    stage: next,
    version: nextVersion,
    versions: [...contract.versions, nextVersion],
    updatedAt: new Intl.DateTimeFormat("pt-BR").format(new Date()),
  };
}

function stageTone(status: string) {
  if (status === "APROVADO INTERNAMENTE") return "success" as const;
  if (status === "EM REVISÃO") return "info" as const;
  return "warning" as const;
}

function toLocalContract(contract: ContractRow): LocalContract {
  const stage: ContractStage = ["ATIVO", "ASSINADO", "ACTIVE", "SIGNED"].includes(contract.status)
    ? "APROVADO INTERNAMENTE"
    : ["AGUARDANDO ASSINATURA", "AWAITING_SIGNATURE", "SENT", "PARTIALLY_SIGNED"].includes(
          contract.status,
        )
      ? "EM REVISÃO"
      : "RASCUNHO";
  return { ...contract, status: stage, stage, versions: [contract.version] };
}

/**
 * Contratos: vendas e locações (asset agreements) por padrão; acordos gerais na
 * EVA Flow; documentos de benefícios só na Cruzeiro do Sul (CRUZEIRO_LIFE), com funeral ou telemedicina.
 */
export function ContractsPage() {
  const { tenant } = useTenantRuntime();
  const scope = usePortfolioScope();
  const isFlow = tenant.product.commercialProductCode === "EVA_FLOW";
  if (isFlow || scope.profile === "FUNERAL") return <BenefitContractsPage isFlow={isFlow} />;
  return <PortfolioContracts scope={scope} />;
}

function BenefitContractsPage({ isFlow }: { isFlow: boolean }) {
  const flowQuery = useFlowAgreements(isFlow);
  const query = useContracts();
  const [search, setSearch] = useState("");
  const [stage, setStage] = useState("TODOS");
  const [selectedNumber, setSelectedNumber] = useState<string>();
  const [showDraft, setShowDraft] = useState(false);
  const [draft, setDraft] = useState<ContractDraft>(emptyDraft);
  const [draftErrors, setDraftErrors] = useState<ContractErrors>({});
  const [draftNotice, setDraftNotice] = useState("");
  const [localContracts, setLocalContracts] = useState<LocalContract[] | null>(null);

  useEffect(() => {
    if (env.useMocks && query.data && localContracts === null)
      setLocalContracts(query.data.map(toLocalContract));
  }, [localContracts, query.data]);
  useEffect(
    () =>
      subscribeDemoReset(() => {
        setLocalContracts(null);
        setSelectedNumber(undefined);
        setShowDraft(false);
        setDraft(emptyDraft);
        setDraftErrors({});
        setDraftNotice("");
        setSearch("");
        setStage("TODOS");
      }),
    [],
  );

  const contracts = localContracts ?? (query.data ?? []).map(toLocalContract);
  const rows = useMemo(
    () =>
      contracts.filter((contract) => {
        const term = search.trim().toLocaleLowerCase("pt-BR");
        return (
          (!term ||
            [contract.number, contract.customer, contract.type]
              .join(" ")
              .toLocaleLowerCase("pt-BR")
              .includes(term)) &&
          (stage === "TODOS" || contract.stage === stage)
        );
      }),
    [contracts, search, stage],
  );
  const selected = contracts.find((contract) => contract.number === selectedNumber) ?? rows[0];

  if (isFlow) {
    if (flowQuery.isLoading) return <Skeleton className="table-skeleton" />;
    if (flowQuery.error)
      return (
        <div role="alert">
          <EmptyState title="Falha ao carregar contratos" description={flowQuery.error.message} />
        </div>
      );
    return (
      <Card
        title="Contratos"
        description="Acordos de cobrança de qualquer produto ou serviço, da Yatta ou do parceiro."
      >
        {(flowQuery.data?.length ?? 0) === 0 ? (
          <EmptyState
            title="Nenhum contrato cadastrado"
            description="A carteira geral ainda não tem contratos neste ambiente."
          />
        ) : (
          <DataTable
            rows={flowQuery.data ?? []}
            getKey={(row) => row.id}
            columns={[
              { key: "number", header: "Contrato", render: (row) => row.number },
              {
                key: "type",
                header: "Modelo",
                render: (row) => agreementKindLabel(row.type).label,
              },
              { key: "origin", header: "Origem", render: (row) => originLabel(row.origin).label },
              {
                key: "status",
                header: "Status",
                render: (row) => <StatusBadge status={contractStatusLabel(row.status)} />,
              },
              { key: "updated", header: "Atualização", render: (row) => row.updatedAt },
            ]}
          />
        )}
      </Card>
    );
  }

  if (query.isLoading) return <Skeleton className="table-skeleton" />;
  if (query.error)
    return (
      <div role="alert">
        <EmptyState title="Falha ao carregar contratos" description={query.error.message} />
      </div>
    );

  function updateDraft<K extends keyof ContractDraft>(field: K, value: ContractDraft[K]) {
    setDraft((current) => ({ ...current, [field]: value }));
    setDraftErrors((current) => ({ ...current, [field]: undefined }));
    setDraftNotice("");
  }

  function createDraft() {
    if (!env.useMocks) return;
    const errors = validateContractDraft(draft);
    if (Object.keys(errors).length) {
      setDraftErrors(errors);
      setDraftNotice("Revise os campos destacados antes de criar o rascunho.");
      return;
    }
    const number = `CL-DEMO-${String(contracts.length + 1).padStart(4, "0")}`;
    const created: LocalContract = {
      number,
      customer: draft.customer.trim(),
      type: draft.type,
      status: "RASCUNHO",
      stage: "RASCUNHO",
      version: "v1",
      versions: ["v1"],
      updatedAt: new Intl.DateTimeFormat("pt-BR").format(new Date()),
    };
    setLocalContracts([created, ...contracts]);
    setSelectedNumber(number);
    setDraft(emptyDraft);
    setDraftErrors({});
    setDraftNotice(
      "Rascunho criado somente nesta demonstração local. Nenhuma assinatura foi solicitada.",
    );
  }

  function moveSelected(next: ContractStage) {
    if (!env.useMocks || !selected) return;
    setLocalContracts(
      contracts.map((contract) =>
        contract.number === selected.number ? advanceContractStage(contract, next) : contract,
      ),
    );
  }

  return (
    <div className="page-stack">
      <section className="page-heading-row">
        <div>
          <p className="eyebrow">OPERAÇÃO · DOCUMENTOS</p>
          <h2>Contratos</h2>
          <p className="muted">
            Crie, revise e aprove internamente os documentos do Cruzeiro Life.
          </p>
        </div>
        <Button
          onClick={() => {
            setShowDraft((current) => !current);
            setDraftNotice("");
          }}
        >
          <FilePlus2 size={16} /> Criar rascunho
        </Button>
      </section>
      <Card
        title="Contratos da operação"
        description="A aprovação nesta tela é interna. Ela não representa assinatura jurídica ou ativação externa."
      >
        {showDraft && (
          <div className="draft-panel">
            <div>
              <strong>Novo rascunho</strong>
              <span>
                {env.useMocks
                  ? "O registro ficará somente nesta sessão demo."
                  : "Criação indisponível até a conexão operacional estar habilitada."}
              </span>
            </div>
            <div className="form-grid">
              <label className="field">
                <span className="field-label">Cliente</span>
                <input
                  value={draft.customer}
                  onChange={(event) => updateDraft("customer", event.target.value)}
                  aria-invalid={Boolean(draftErrors.customer)}
                  placeholder="Nome do cliente"
                />
                {draftErrors.customer && (
                  <span className="field-error">{draftErrors.customer}</span>
                )}
              </label>
              <label className="field">
                <span className="field-label">Tipo de benefício</span>
                <select
                  value={draft.type}
                  onChange={(event) => updateDraft("type", event.target.value)}
                  aria-invalid={Boolean(draftErrors.type)}
                >
                  <option value="" disabled>
                    Selecione uma opção
                  </option>
                  <option>Plano funerário</option>
                  <option>Telemedicina</option>
                  <option>Funeral + telemedicina</option>
                </select>
                {draftErrors.type && <span className="field-error">{draftErrors.type}</span>}
              </label>
            </div>
            {draftNotice && (
              <p className="form-status" role="status">
                {draftNotice}
              </p>
            )}
            <div className="card-actions">
              <Button
                variant="secondary"
                onClick={() => {
                  setShowDraft(false);
                  setDraftErrors({});
                }}
              >
                Fechar
              </Button>
              <Button onClick={createDraft} disabled={!env.useMocks}>
                Salvar rascunho
              </Button>
            </div>
          </div>
        )}
        <div className="toolbar" aria-label="Filtros de contratos">
          <label className="search-box">
            <Search size={16} aria-hidden="true" />
            <span className="sr-only">Buscar contrato</span>
            <input
              value={search}
              onChange={(event) => setSearch(event.target.value)}
              placeholder="Buscar número, cliente ou tipo"
            />
          </label>
          <select
            value={stage}
            onChange={(event) => setStage(event.target.value)}
            aria-label="Filtrar por etapa"
          >
            <option value="TODOS">Todas as etapas</option>
            <option value="RASCUNHO">Rascunho</option>
            <option value="EM REVISÃO">Em revisão</option>
            <option value="APROVADO INTERNAMENTE">Aprovado internamente</option>
          </select>
        </div>
        {contractListState(contracts.length, rows.length) !== "ready" ? (
          <EmptyState
            title={
              contracts.length === 0 ? "Nenhum contrato cadastrado" : "Nenhum contrato encontrado"
            }
            description={
              contracts.length === 0
                ? "Crie um rascunho demonstrativo para começar a revisão interna."
                : "Ajuste a busca ou os filtros para localizar um contrato."
            }
          />
        ) : (
          <DataTable
            rows={rows}
            getKey={(contract) => contract.number}
            columns={[
              {
                key: "number",
                header: "Contrato",
                render: (contract) => (
                  <button
                    className="table-link"
                    type="button"
                    onClick={() => setSelectedNumber(contract.number)}
                  >
                    {contract.number}
                  </button>
                ),
              },
              { key: "customer", header: "Cliente", render: (contract) => contract.customer },
              {
                key: "type",
                header: "Tipo",
                render: (contract) => generalStatusLabel(contract.type).label,
              },
              {
                key: "status",
                header: "Etapa",
                render: (contract) => (
                  <Badge tone={stageTone(contract.stage)}>{contract.stage}</Badge>
                ),
              },
              { key: "version", header: "Versão", render: (contract) => contract.version },
              { key: "updated", header: "Atualizado", render: (contract) => contract.updatedAt },
            ]}
          />
        )}
      </Card>
      {selected && (
        <Card
          title={`Detalhe · ${selected.number}`}
          description={`${selected.customer} · ${selected.type}`}
        >
          <div className="three-feature-grid">
            <div className="feature-item">
              <strong>Status da revisão</strong>
              <p>
                <Badge tone={stageTone(selected.stage)}>{selected.stage}</Badge>
              </p>
            </div>
            <div className="feature-item">
              <strong>Versões</strong>
              <p>{selected.versions.join(" · ")}</p>
            </div>
            <div className="feature-item">
              <strong>Assinatura jurídica</strong>
              <p>Não solicitada nesta homologação.</p>
            </div>
          </div>
          <div className="card-actions">
            <Button variant="ghost" onClick={() => window.print()}>
              <FileText size={16} /> Prévia de PDF
            </Button>
            {selected.stage === "RASCUNHO" && (
              <Button onClick={() => moveSelected("EM REVISÃO")} disabled={!env.useMocks}>
                Enviar para revisão
              </Button>
            )}
            {selected.stage === "EM REVISÃO" && (
              <Button
                onClick={() => moveSelected("APROVADO INTERNAMENTE")}
                disabled={!env.useMocks}
              >
                <CheckCircle2 size={16} /> Aprovar internamente
              </Button>
            )}
            {selected.stage === "APROVADO INTERNAMENTE" && (
              <span className="muted">Aprovado internamente · sem assinatura jurídica</span>
            )}
          </div>
        </Card>
      )}
    </div>
  );
}

import {
  ArrowLeft,
  Building2,
  CircleAlert,
  FileText,
  ListTodo,
  ReceiptText,
  Tags,
  Users,
} from "lucide-react";
import { Link, useParams } from "react-router-dom";
import { formatBRL } from "@yatta/domain";
import { Badge, Button, Card, Skeleton } from "../components/ui";
import { useCustomer360Customer } from "../data/supergestor-data";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { PlanInstallmentsCard } from "../components/plan/PlanInstallmentsCard";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { isPlanCompany } from "../lib/portfolio-profile";

export function Customer360Page() {
  const { id } = useParams();
  const query = useCustomer360Customer(id);
  const { tenant, hasModule } = useTenantRuntime();
  // Mensalidades e baixa no balcão: só empresa de planos, com o banco
  // conectado. A demonstração continua igual.
  const showInstallments =
    !env.useMocks && isPlanCompany(hasModule, tenant.product.commercialProductCode);
  if (query.isLoading) {
    return (
      <div className="query-state" role="status" aria-label="Carregando visão 360 do cliente">
        <Skeleton className="detail-skeleton" />
      </div>
    );
  }
  if (query.error)
    return (
      <div className="query-state query-error" role="alert">
        <CircleAlert size={20} aria-hidden="true" />
        <div>
          <strong>Não foi possível carregar o cliente.</strong>
          <span>Tente novamente em alguns instantes.</span>
          <Link className="button button-secondary" to="/clientes">
            Voltar para clientes
          </Link>
        </div>
      </div>
    );
  const customer = query.data;
  if (!customer)
    return (
      <div className="empty-state">
        <strong>Cliente não encontrado</strong>
        <p>O cadastro informado não está disponível ou não pertence a esta base.</p>
        <Link className="button button-secondary" to="/clientes">
          Voltar para clientes
        </Link>
      </div>
    );
  const risk = generalStatusLabel(customer.riskLevel);
  return (
    <div className="page-stack">
      <Link className="back-link" to="/clientes">
        <ArrowLeft size={16} /> Voltar
      </Link>
      <Card>
        <div className="customer-hero">
          <div className="large-avatar">
            {customer.kind === "LEGAL_ENTITY" ? <Building2 size={24} /> : <Users size={24} />}
          </div>
          <div>
            <p className="eyebrow">VISÃO 360 DO CLIENTE</p>
            <h2>{customer.displayName}</h2>
            <p>
              {customer.identifier} · {customer.contact}
            </p>
            <div className="badge-row">
              <Badge tone="info">
                {customer.customerOrigin === "PREEXISTING"
                  ? "Cliente preexistente"
                  : customer.customerOrigin === "NEW_ACQUISITION"
                    ? "Nova aquisição"
                    : "Origem não informada"}
              </Badge>
              <span className="muted">
                Responsável: {customer.responsibleSeller ?? "Não atribuído"}
              </span>
            </div>
          </div>
          <div className="customer-actions">
            <Button
              variant="secondary"
              disabled
              title="A edição será habilitada quando o fluxo estiver conectado."
            >
              Edição indisponível na demonstração
            </Button>
          </div>
        </div>
      </Card>
      <nav className="tabs" aria-label="Seções da visão 360 do cliente">
        <a href="#resumo">Resumo</a>
        <span className="tab-disabled" aria-disabled="true">
          Pessoas · em breve
        </span>
        <span className="tab-disabled" aria-disabled="true">
          Benefícios · em breve
        </span>
        <span className="tab-disabled" aria-disabled="true">
          Documentos · em breve
        </span>
        <span className="tab-disabled" aria-disabled="true">
          Histórico · em breve
        </span>
      </nav>
      <section className="metric-grid metric-grid-four">
        <article className="metric-card">
          <ReceiptText size={20} />
          <span>Saldo em aberto</span>
          <strong>{formatBRL(BigInt(customer.outstandingCents))}</strong>
          <small>{customer.openInvoices} cobrança(s)</small>
        </article>
        <article className="metric-card">
          <FileText size={20} />
          <span>Contratos e acordos</span>
          <strong>{customer.contracts + customer.agreements}</strong>
          <small>{customer.subscriptions} assinatura(s)</small>
        </article>
        <article className="metric-card">
          <ListTodo size={20} />
          <span>Tarefas abertas</span>
          <strong>{customer.openTasks}</strong>
          <small>Ações pendentes</small>
        </article>
        <article className="metric-card">
          <Tags size={20} />
          <span>Risco</span>
          <StatusBadge status={risk} />
          <small>{generalStatusLabel(customer.financialStatus).label}</small>
        </article>
      </section>
      <div className="two-column" id="resumo">
        <Card title="Dados do cadastro">
          <div className="member-list">
            <div className="member-row">
              <div>
                <strong>Cadastro</strong>
                <span>{generalStatusLabel(customer.registrationStatus ?? "Cadastrado").label}</span>
              </div>
              <StatusBadge status={generalStatusLabel(customer.registrationStatus ?? "ACTIVE")} />
            </div>
            <div className="member-row">
              <div>
                <strong>Contrato</strong>
                <span>Estado independente do cadastro</span>
              </div>
              <Badge tone="info">
                {generalStatusLabel(customer.contractStatus ?? "Sem contrato").label}
              </Badge>
            </div>
            <div className="member-row">
              <div>
                <strong>Acesso</strong>
                <span>Não determina benefício</span>
              </div>
              <Badge tone="info">
                {generalStatusLabel(customer.accessStatus ?? "Não iniciado").label}
              </Badge>
            </div>
            <div className="member-row">
              <div>
                <strong>Benefício</strong>
                <span>Elegibilidade e ativação separadas</span>
              </div>
              <Badge tone="info">
                {generalStatusLabel(customer.benefitStatus ?? "Não ativado").label}
              </Badge>
            </div>
          </div>
        </Card>
        <Card title="Linha do tempo">
          <ol className="timeline">
            <li>
              <strong>Visão 360 atualizada</strong>
              <span>Identidades, contratos e recebíveis consolidados</span>
            </li>
            <li>
              <strong>Última movimentação</strong>
              <span>
                {customer.lastEventAt
                  ? new Date(customer.lastEventAt).toLocaleString("pt-BR")
                  : "Sem evento"}
              </span>
            </li>
            <li>
              <strong>Verificação de duplicidade</strong>
              <span>Nenhuma fusão automática pendente</span>
            </li>
          </ol>
        </Card>
      </div>
      {showInstallments && <PlanInstallmentsCard customerAccountId={customer.id} />}
    </div>
  );
}

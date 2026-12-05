import {
  ArrowLeft,
  Building2,
  CarFront,
  FileText,
  HeartPulse,
  ShieldCheck,
  WalletCards,
} from "lucide-react";
import { Link, useParams } from "react-router-dom";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { useCustomer } from "../data/platform-data";
import { useAssetCustomers } from "../data/assets-platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";

export function CustomerDetailPage() {
  const { id } = useParams();
  const { hasModule } = useTenantRuntime();
  const assetVertical = hasModule("assets");
  const familyQuery = useCustomer(id);
  const assetQuery = useAssetCustomers();

  if (assetVertical) {
    if (assetQuery.isLoading) return <Skeleton className="detail-skeleton" />;
    const customer = assetQuery.data?.find((item) => item.id === id) ?? assetQuery.data?.[0];
    if (assetQuery.error || !customer) {
      return (
        <EmptyState
          title="Cliente não encontrado"
          description={assetQuery.error?.message ?? "Cadastro indisponível."}
        />
      );
    }

    return (
      <div className="page-stack">
        <Link className="back-link" to="/clientes">
          <ArrowLeft size={16} /> Voltar para clientes
        </Link>
        <Card>
          <div className="customer-hero">
            <div className="large-avatar">{customer.name.slice(0, 2).toUpperCase()}</div>
            <div>
              <p className="eyebrow">CLIENTE / CONTRAPARTE</p>
              <h2>{customer.name}</h2>
              <p>
                {customer.documentType} {customer.document} · {customer.contact}
              </p>
            </div>
            <div className="customer-actions">
              <Button variant="secondary">Editar cadastro</Button>
              <Button>Novo contrato</Button>
            </div>
          </div>
        </Card>

        <section className="metric-grid metric-grid-four">
          <article className="metric-card">
            <FileText size={20} />
            <span>Contratos ativos</span>
            <strong>{customer.activeAgreements}</strong>
            <small>{customer.relationship}</small>
          </article>
          <article className="metric-card">
            <WalletCards size={20} />
            <span>Saldo em aberto</span>
            <strong>{customer.openBalance}</strong>
            <small>Parcelas e aluguéis</small>
          </article>
          <article className="metric-card">
            <CarFront size={20} />
            <span>Veículos</span>
            <strong>1</strong>
            <small>Venda ou locação</small>
          </article>
          <article className="metric-card">
            <Building2 size={20} />
            <span>Imóveis</span>
            <strong>0</strong>
            <small>Locações vinculadas</small>
          </article>
        </section>

        <div className="two-column">
          <Card title="Acesso à segunda via">
            <p>
              O cliente pode consultar parcelas com CPF ou CNPJ, confirmar OTP e emitir Pix ou
              boleto com valor atualizado.
            </p>
            <Link to="/segunda-via">
              <Button variant="secondary">Abrir portal de pagamento</Button>
            </Link>
          </Card>
          <Card title="Situação financeira">
            <StatusBadge status={generalStatusLabel(customer.status)} />
            <p>{customer.openBalance} pendente no ambiente demonstrativo.</p>
          </Card>
        </div>
      </div>
    );
  }

  if (familyQuery.isLoading) return <Skeleton className="detail-skeleton" />;
  if (familyQuery.error || !familyQuery.data) {
    return (
      <EmptyState
        title="Família não encontrada"
        description={familyQuery.error?.message ?? "Cadastro indisponível."}
      />
    );
  }
  const customer = familyQuery.data;

  return (
    <div className="page-stack">
      <Link className="back-link" to="/clientes">
        <ArrowLeft size={16} /> Voltar para clientes
      </Link>
      <Card>
        <div className="customer-hero">
          <div className="large-avatar">{customer.holder.slice(0, 2).toUpperCase()}</div>
          <div>
            <p className="eyebrow">FAMÍLIA</p>
            <h2>{customer.name}</h2>
            <p>
              {customer.holder} · {customer.phone}
            </p>
          </div>
          <div className="customer-actions">
            <Button variant="secondary">Editar cadastro</Button>
            <Button>Nova contratação</Button>
          </div>
        </div>
      </Card>
      <section className="metric-grid metric-grid-four">
        <article className="metric-card">
          <ShieldCheck size={20} />
          <span>Plano funerário</span>
          <strong>{generalStatusLabel(customer.funeral).label}</strong>
          <small>Situação atual</small>
        </article>
        <article className="metric-card">
          <HeartPulse size={20} />
          <span>Telemedicina</span>
          <strong>{generalStatusLabel(customer.telemedicine).label}</strong>
          <small>Elegibilidade comercial</small>
        </article>
        <article className="metric-card">
          <WalletCards size={20} />
          <span>Financeiro</span>
          <strong>{customer.balance}</strong>
          <small>Visão consolidada</small>
        </article>
        <article className="metric-card">
          <FileText size={20} />
          <span>Documentos</span>
          <strong>Privados</strong>
          <small>Contratos e evidências</small>
        </article>
      </section>
      <Card title="Responsável comercial">
        <p>{customer.seller}</p>
        <Badge tone="info">ORIGEM PRESERVADA</Badge>
      </Card>
    </div>
  );
}

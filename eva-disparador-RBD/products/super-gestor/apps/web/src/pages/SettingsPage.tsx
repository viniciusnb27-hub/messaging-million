import { Link } from "react-router-dom";
import { useAuth } from "../auth/AuthProvider";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { isPlanCompany } from "../lib/portfolio-profile";
import { useCanManageStaffAccess } from "../lib/staff-access";
import { Card, Field, Button, Badge } from "../components/ui";
import { PaymentSettingsShortcut } from "../components/payments";
import { moduleLabel, planLabel } from "../lib/status-labels";

function approval(value: boolean) {
  return value ? "aprovado" : "pendente";
}

export function SettingsPage() {
  const { tenant, hasModule } = useTenantRuntime();
  // Mostra os módulos contratados pelo parceiro; dependências técnicas
  // resolvidas pela plataforma (ex.: catálogo de produtos) ficam de fora.
  const contractedModules = tenant.modules.filter((module) => hasModule(module));
  const { businessConfig } = tenant;
  const { user } = useAuth();
  const planCompany = isPlanCompany(hasModule, tenant.product.commercialProductCode);
  const { canManage } = useCanManageStaffAccess(tenant.slug, planCompany ? user?.id : undefined);
  // Regras do plano e etapas da assistência: empresa de planos, administrador e
  // banco conectado. A demonstração continua igual.
  const showPlanSettings = !env.useMocks && planCompany && canManage;
  return (
    <div className="settings-grid">
      <Card title="Empresa">
        <div className="form-grid">
          <Field label="Nome fantasia">
            <input defaultValue={tenant.organization.tradeName} />
          </Field>
          <Field label="Identificador">
            <input defaultValue={tenant.slug} disabled />
          </Field>
          <Field label="Fuso horário">
            <input defaultValue={tenant.organization.timezone} />
          </Field>
          <Field label="Plano">
            <input defaultValue={planLabel(tenant.product.planCode)} disabled />
          </Field>
        </div>
        <div className="card-actions">
          <Button>Salvar configurações</Button>
        </div>
      </Card>

      {hasModule("integrations") && <PaymentSettingsShortcut />}

      {showPlanSettings && (
        <Card
          title="Operação do plano"
          description="Regras do plano e etapas da assistência. Só o administrador altera."
        >
          <ul className="feature-list">
            <li>
              <Link to="/configuracoes/regras-do-plano">Regras do plano</Link>
            </li>
            {hasModule("funeral_assistance") && (
              <li>
                <Link to="/configuracoes/assistencia">
                  Etapas da assistência e tolerância de atraso
                </Link>
              </li>
            )}
          </ul>
        </Card>
      )}

      <Card title="Módulos habilitados">
        <div className="module-badges">
          {contractedModules.map((module) => (
            <Badge key={module} tone="info">
              {moduleLabel(module)}
            </Badge>
          ))}
        </div>
      </Card>

      <Card title="Liberação para produção">
        <ul className="feature-list">
          <li>Preços: {approval(businessConfig.pricingApproved)}</li>
          <li>Divisão de pagamentos: {approval(businessConfig.splitApproved)}</li>
          <li>Comissões: {approval(businessConfig.commissionApproved)}</li>
          <li>Contratos: {approval(businessConfig.legalDocumentsApproved)}</li>
          <li>Migração de dados: {approval(businessConfig.migrationApproved)}</li>
        </ul>
      </Card>
    </div>
  );
}

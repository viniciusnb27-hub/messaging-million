import { CheckCircle2, CircleAlert, Clock3, FileCheck2, Info, Send } from "lucide-react";
import { useState } from "react";
import { DataTable } from "../components/DataTable";
import { StatusBadge } from "../components/StatusBadge";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { useTelemedicine } from "../data/platform-data";
import { env } from "../lib/env";
import { generalStatusLabel, normalizeStatusCode, type StatusLabel } from "../lib/status-labels";

/**
 * Situação da vida no parceiro de telemedicina (telemedicine_enrollments.status).
 * O banco grava em inglês (CHECK: PENDING, PROVISIONING, ACTIVE, SUSPENDED,
 * CANCELLED, ERROR); a demonstração usa apelidos em português (ATIVO).
 */
export type EnrollmentStatus =
  "ACTIVE" | "PENDING" | "PROVISIONING" | "SUSPENDED" | "CANCELLED" | "ERROR" | "UNKNOWN";

const enrollmentStatusAliases: Readonly<Record<string, EnrollmentStatus>> = {
  ACTIVE: "ACTIVE",
  ATIVO: "ACTIVE",
  ATIVA: "ACTIVE",
  PENDING: "PENDING",
  PENDENTE: "PENDING",
  PROVISIONING: "PROVISIONING",
  EM_ATIVACAO: "PROVISIONING",
  SUSPENDED: "SUSPENDED",
  SUSPENSO: "SUSPENDED",
  SUSPENSA: "SUSPENDED",
  CANCELLED: "CANCELLED",
  CANCELED: "CANCELLED",
  CANCELADO: "CANCELLED",
  CANCELADA: "CANCELLED",
  ERROR: "ERROR",
  ERRO: "ERROR",
  PROVISIONING_FAILED: "ERROR",
};

export function enrollmentStatus(code: string | null | undefined): EnrollmentStatus {
  return enrollmentStatusAliases[normalizeStatusCode(code)] ?? "UNKNOWN";
}

/**
 * Primeiro acesso do beneficiário. A view app_telemedicine_directory devolve
 * "Pendente" (sem link) ou "Enviado" (link de acesso gravado). "Concluído" e
 * "Aguardando consentimento" só aparecem na demonstração.
 */
export type FirstAccessStatus = "PENDING" | "SENT" | "COMPLETED" | "AWAITING_CONSENT" | "UNKNOWN";

const firstAccessAliases: Readonly<Record<string, FirstAccessStatus>> = {
  PENDING: "PENDING",
  PENDENTE: "PENDING",
  SENT: "SENT",
  ENVIADO: "SENT",
  ENVIADA: "SENT",
  AVAILABLE: "SENT",
  COMPLETED: "COMPLETED",
  CONCLUIDO: "COMPLETED",
  CONCLUIDA: "COMPLETED",
};

export function firstAccessStatus(value: string | null | undefined): FirstAccessStatus {
  const key = normalizeStatusCode(value);
  if (key.includes("CONSENT")) return "AWAITING_CONSENT";
  return firstAccessAliases[key] ?? "UNKNOWN";
}

/** Rótulo em português da situação no parceiro, pelo mapa geral de status-labels. */
export function enrollmentStatusLabel(code: string | null | undefined): StatusLabel {
  const status = enrollmentStatus(code);
  if (status === "ERROR") return generalStatusLabel("PROVISIONING_FAILED");
  if (status === "UNKNOWN") return generalStatusLabel(code);
  return generalStatusLabel(status);
}

export type OperationalStateKey =
  | "available"
  | "awaiting_access"
  | "awaiting_consent"
  | "pending"
  | "provisioning"
  | "suspended"
  | "cancelled"
  | "error"
  | "awaiting_data";

export interface OperationalState extends StatusLabel {
  key: OperationalStateKey;
}

function state(key: OperationalStateKey, label: StatusLabel): OperationalState {
  return { key, ...label };
}

/**
 * Estado de acesso que o operador vê. "Disponível" exige a vida ativa no
 * parceiro e o link de primeiro acesso enviado (ou concluído na demonstração).
 * O consentimento simulado nunca libera acesso: no máximo passa a vida para
 * "Aguardando ativação".
 */
export function operationalState(
  status: string,
  firstAccess: string,
  simulatedConsent = false,
): OperationalState {
  const enrollment = enrollmentStatus(status);
  const access = firstAccessStatus(firstAccess);
  switch (enrollment) {
    case "ACTIVE":
      if (access === "SENT" || access === "COMPLETED")
        return state("available", generalStatusLabel("AVAILABLE"));
      return state("awaiting_access", { label: "Aguardando acesso", tone: "info" });
    case "PROVISIONING":
      return state("provisioning", generalStatusLabel("PROVISIONING"));
    case "SUSPENDED":
      return state("suspended", { label: "Acesso suspenso", tone: "danger" });
    case "CANCELLED":
      return state("cancelled", { label: "Sem acesso", tone: "neutral" });
    case "ERROR":
      return state("error", generalStatusLabel("PROVISIONING_FAILED"));
    case "PENDING":
    case "UNKNOWN":
      break;
  }
  if (access === "AWAITING_CONSENT" && !simulatedConsent)
    return state("awaiting_consent", { label: "Aguardando consentimento", tone: "warning" });
  if (enrollment === "PENDING" || access === "AWAITING_CONSENT")
    return state("pending", { label: "Aguardando ativação", tone: "warning" });
  return state("awaiting_data", generalStatusLabel("AWAITING_DATA"));
}

export function telemedicineListState(count: number) {
  return count === 0 ? ("empty" as const) : ("ready" as const);
}

const reviewStates: ReadonlySet<OperationalStateKey> = new Set([
  "awaiting_consent",
  "pending",
  "provisioning",
  "suspended",
  "error",
  "awaiting_data",
]);

export interface TelemedicineSummary {
  total: number;
  available: number;
  awaitingAccess: number;
  inReview: number;
}

/** Números do resumo. Vida cancelada entra só no total. */
export function telemedicineSummary(
  entries: readonly { id: string; status: string; firstAccess: string }[],
  simulatedConsent: Readonly<Record<string, boolean>> = {},
): TelemedicineSummary {
  const keys = entries.map(
    (entry) => operationalState(entry.status, entry.firstAccess, simulatedConsent[entry.id]).key,
  );
  return {
    total: entries.length,
    available: keys.filter((key) => key === "available").length,
    awaitingAccess: keys.filter((key) => key === "awaiting_access").length,
    inReview: keys.filter((key) => reviewStates.has(key)).length,
  };
}

const actionIcons = { done: CheckCircle2, wait: Clock3, alert: CircleAlert } as const;

function MutedAction({ icon, children }: { icon?: keyof typeof actionIcons; children: string }) {
  if (!icon) return <span className="muted">{children}</span>;
  const Icon = actionIcons[icon];
  return (
    <span className="muted">
      <Icon size={15} /> {children}
    </span>
  );
}

export function TelemedicinePage() {
  const query = useTelemedicine();
  const [simulatedConsent, setSimulatedConsent] = useState<Record<string, boolean>>({});
  if (query.isLoading) return <Skeleton className="table-skeleton" />;
  if (query.error)
    return (
      <div role="alert">
        <EmptyState title="Falha ao carregar telemedicina" description={query.error.message} />
      </div>
    );
  const demo = env.useMocks;
  const entries = query.data ?? [];
  const summary = telemedicineSummary(entries, simulatedConsent);
  const simulateConsent = (id: string) => {
    setSimulatedConsent((current) => ({ ...current, [id]: true }));
  };
  return (
    <div className="page-stack">
      <section className="page-heading-row">
        <div>
          <p className="eyebrow">OPERAÇÃO · BENEFÍCIOS</p>
          <h2>Telemedicina</h2>
          <p className="muted">
            Acompanhe elegibilidade, requisitos e acesso do beneficiário em linguagem operacional.
          </p>
        </div>
      </section>
      {demo ? (
        <div className="inline-notice" role="note">
          <CircleAlert size={18} />
          <div>
            <strong>Fluxo em homologação</strong>
            <span>
              Os dados desta tela são fictícios. O acesso só será disponibilizado após consentimento
              e recibo operacional válido. O botão de consentimento apenas simula a mudança de
              estado nesta sessão e não confirma consentimento real nem envia uma solicitação
              clínica.
            </span>
          </div>
        </div>
      ) : (
        <div className="inline-notice" role="note">
          <Info size={18} />
          <div>
            <strong>Situação registrada no sistema</strong>
            <span>
              A lista mostra a situação de cada vida gravada no sistema. A ativação no parceiro de
              telemedicina, o envio do link e o consentimento do titular ainda não são feitos por
              esta tela.
            </span>
          </div>
        </div>
      )}
      <section className="metric-grid metric-grid-four" aria-label="Resumo da telemedicina">
        <article className="metric-card">
          <span>Beneficiários</span>
          <strong>{summary.total}</strong>
          <small>Vidas acompanhadas</small>
        </article>
        <article className="metric-card">
          <span>Disponíveis</span>
          <strong>{summary.available}</strong>
          <small>Ativos com link de acesso</small>
        </article>
        <article className="metric-card">
          <span>Aguardando acesso</span>
          <strong>{summary.awaitingAccess}</strong>
          <small>Ativos sem link enviado</small>
        </article>
        <article className="metric-card">
          <span>Em conferência</span>
          <strong>{summary.inReview}</strong>
          <small>Pendências, suspensões e falhas</small>
        </article>
      </section>
      <Card
        title="Elegibilidade e acesso"
        description="O operador acompanha o estado e age somente quando há uma próxima etapa válida."
      >
        {telemedicineListState(entries.length) === "empty" ? (
          <div role="status">
            <EmptyState
              title="Nenhum beneficiário em acompanhamento"
              description="Quando houver uma elegibilidade registrada, ela aparecerá nesta lista."
            />
          </div>
        ) : (
          <DataTable
            rows={entries}
            getKey={(entry) => entry.id}
            columns={[
              {
                key: "person",
                header: "Beneficiário",
                render: (entry) => (
                  <div>
                    <strong>{entry.person}</strong>
                    <div className="muted">{entry.family}</div>
                  </div>
                ),
              },
              {
                key: "enrollment",
                header: "Benefício",
                render: (entry) => <StatusBadge status={enrollmentStatusLabel(entry.status)} />,
              },
              {
                key: "access",
                header: "Acesso",
                render: (entry) => {
                  const current = operationalState(
                    entry.status,
                    entry.firstAccess,
                    simulatedConsent[entry.id],
                  );
                  return <Badge tone={current.tone}>{current.label}</Badge>;
                },
              },
              {
                key: "first-access",
                header: "Primeiro acesso",
                render: (entry) => generalStatusLabel(entry.firstAccess).label,
              },
              {
                key: "action",
                header: "Próxima ação",
                render: (entry) => {
                  const current = operationalState(
                    entry.status,
                    entry.firstAccess,
                    simulatedConsent[entry.id],
                  );
                  switch (current.key) {
                    case "available":
                      if (firstAccessStatus(entry.firstAccess) === "COMPLETED")
                        return <MutedAction icon="done">Acesso confirmado</MutedAction>;
                      return (
                        <Button
                          variant="ghost"
                          disabled
                          title="Disponível após habilitação do fluxo operacional"
                        >
                          <Send size={15} /> Reenviar orientação
                        </Button>
                      );
                    case "awaiting_access":
                      return <MutedAction icon="wait">Aguardar link de acesso</MutedAction>;
                    case "awaiting_consent":
                      if (demo)
                        return (
                          <Button
                            variant="ghost"
                            onClick={() => simulateConsent(entry.id)}
                            title="Altera somente o estado desta demonstração local"
                          >
                            <FileCheck2 size={15} /> Simular consentimento (demo)
                          </Button>
                        );
                      return (
                        <MutedAction icon="wait">Aguardar consentimento do titular</MutedAction>
                      );
                    case "pending":
                    case "provisioning":
                      return <MutedAction icon="wait">Aguardar ativação</MutedAction>;
                    case "suspended":
                      return <MutedAction icon="alert">Conferir a situação do plano</MutedAction>;
                    case "error":
                      return <MutedAction icon="alert">Conferir a integração</MutedAction>;
                    case "cancelled":
                      return <MutedAction>Nenhuma ação</MutedAction>;
                    case "awaiting_data":
                      return <MutedAction icon="wait">Aguardar requisitos</MutedAction>;
                  }
                },
              },
            ]}
          />
        )}
      </Card>
      <Card
        title="Orientação operacional"
        description="Consentimento e requisitos devem ser conduzidos pelo titular no fluxo adequado."
      >
        <div className="three-feature-grid">
          <div className="feature-item">
            <strong>
              <FileCheck2 size={17} /> 1. Conferir dados
            </strong>
            <p>Verifique o cadastro e a elegibilidade antes de solicitar o acesso.</p>
          </div>
          <div className="feature-item">
            <strong>
              <CheckCircle2 size={17} /> 2. Aguardar consentimento
            </strong>
            <p>O operador não confirma consentimento em nome do titular.</p>
          </div>
          <div className="feature-item">
            <strong>
              <Send size={17} /> 3. Orientar o acesso
            </strong>
            <p>Reenviar orientação só aparece após o estado operacional permitir.</p>
          </div>
        </div>
      </Card>
    </div>
  );
}

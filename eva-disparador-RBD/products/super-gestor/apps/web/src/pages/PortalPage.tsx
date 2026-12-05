import {
  Building2,
  CarFront,
  CarTaxiFront,
  FileText,
  HeartPulse,
  ShieldCheck,
  WalletCards,
} from "lucide-react";
import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react";
import { Link, useNavigate, useSearchParams } from "react-router-dom";
import { Badge, Button, Card, EmptyState, Field } from "../components/ui";
import { useAuth } from "../auth/AuthProvider";
import { useTenantRuntime } from "../config/TenantRuntime";
import { formatCpfCnpj, isValidCpf, onlyDigits } from "../components/second-copy/document";
import { PortalError, type PortalInvoke } from "../components/second-copy/portal-client";
import {
  createFamilyPortalApi,
  formatCents,
  formatDate,
  installmentStatusLabel,
  isFamilyPortalTenant,
  memberStatusLabel,
  planStatusLabel,
  productLabel,
  relationshipLabel,
  splitInstallments,
  telemedicineStatusLabel,
  waitingPeriodText,
  type FamilyPortalApi,
  type FamilyPortalOverview,
} from "../data/family-portal";
import { env } from "../lib/env";
import { supabase } from "../lib/supabase";

export type PortalDemoState = "first-access" | "expired" | "denied" | "ready";

export function getPortalDemoState(value: string | null): PortalDemoState {
  if (value === "primeiro-acesso") return "first-access";
  if (value === "sessao-expirada") return "expired";
  if (value === "permissao-negada") return "denied";
  return "ready";
}

/** Demonstração (VITE_USE_MOCKS) e tenants sem planos: tela fictícia, sem dados reais. */
function PortalDemoPage() {
  const { tenant, hasModule } = useTenantRuntime();
  const { signOut } = useAuth();
  const navigate = useNavigate();
  const assetVertical = hasModule("assets");
  const [searchParams] = useSearchParams();
  const demoState = getPortalDemoState(searchParams.get("estado"));
  const isFirstAccess = demoState === "first-access";
  const isExpired = demoState === "expired";
  const isDenied = demoState === "denied";

  async function exitDemo() {
    await signOut();
    navigate("/login", { replace: true });
  }

  return (
    <div className="public-page">
      <div className="portal-page">
        <header className="portal-header">
          <div>
            <p className="eyebrow">PORTAL DO CLIENTE</p>
            <h1>{tenant.branding.shortName}</h1>
            <p>
              {assetVertical
                ? "Acompanhe contratos, ativos, parcelas e pagamentos em um só lugar."
                : "Acompanhe seus contratos, benefícios e cobranças em um só lugar."}
            </p>
          </div>
          <Button variant="secondary" onClick={() => void exitDemo()}>
            Sair da demonstração
          </Button>
        </header>

        <div className="demo-warning" role="status">
          Ambiente de demonstração segura · dados fictícios · nenhuma ação externa será executada.
        </div>

        {isFirstAccess && (
          <Card>
            <Badge tone="warning">PRIMEIRO ACESSO</Badge>
            <h2>Configure seu primeiro acesso</h2>
            <p>
              Este fluxo é apenas demonstrativo. A criação de senha e a confirmação por código ainda
              não estão disponíveis.
            </p>
            <Link to="/portal">
              <Button variant="secondary">Voltar ao portal</Button>
            </Link>
          </Card>
        )}
        {isExpired && (
          <Card>
            <Badge tone="warning">SESSÃO EXPIRADA</Badge>
            <h2>É necessário entrar novamente</h2>
            <p>
              Por segurança, esta demonstração não mantém uma sessão real nem recupera credenciais.
            </p>
            <Link to="/login">
              <Button>Voltar ao acesso</Button>
            </Link>
          </Card>
        )}
        {isDenied && (
          <Card>
            <Badge tone="danger">PERMISSÃO NEGADA</Badge>
            <h2>Este conteúdo não está disponível</h2>
            <p>
              O perfil demonstrativo não possui permissão para abrir este recurso. Nenhum dado foi
              exposto.
            </p>
            <Link to="/portal">
              <Button variant="secondary">Voltar ao portal</Button>
            </Link>
          </Card>
        )}

        {!isFirstAccess && !isExpired && !isDenied && (
          <section className="portal-grid">
            {hasModule("funeral_assistance") && (
              <Card>
                <ShieldCheck size={24} />
                <h2>Plano funerário</h2>
                <Badge tone="success">ATIVO</Badge>
                <p>Consulte cobertura, carência, dependentes e forma de acionamento.</p>
                <Button variant="secondary">Ver cobertura</Button>
              </Card>
            )}

            {hasModule("telemedicine") && (
              <Card>
                <HeartPulse size={24} />
                <h2>Telemedicina</h2>
                <Badge tone="warning">INDISPONÍVEL NA DEMONSTRAÇÃO</Badge>
                <p>
                  O acesso clínico depende de consentimento e integração homologada. Nenhum link
                  clínico é emitido aqui.
                </p>
                <Link to="/portal?estado=permissao-negada">
                  <Button variant="secondary">Ver motivo</Button>
                </Link>
              </Card>
            )}

            {hasModule("vehicle_sales") && (
              <Card>
                <CarFront size={24} />
                <h2>Veículo comprado</h2>
                <Badge tone="success">CONTRATO ATIVO</Badge>
                <p>Consulte saldo, parcelas, documentos e situação da transferência.</p>
                <Button variant="secondary">Ver contrato</Button>
              </Card>
            )}

            {hasModule("property_leases") && (
              <Card>
                <Building2 size={24} />
                <h2>Imóvel alugado</h2>
                <Badge tone="success">LOCAÇÃO ATIVA</Badge>
                <p>Contrato, vencimentos, reajustes e comprovantes.</p>
                <Button variant="secondary">Ver locação</Button>
              </Card>
            )}

            {hasModule("vehicle_rentals") && (
              <Card>
                <CarTaxiFront size={24} />
                <h2>Veículo alugado</h2>
                <Badge tone="success">LOCAÇÃO ATIVA</Badge>
                <p>Pagamentos, quilometragem, inspeções e responsabilidades.</p>
                <Button variant="secondary">Ver veículo</Button>
              </Card>
            )}

            {hasModule("billing") && (
              <Card>
                <WalletCards size={24} />
                <h2>Financeiro</h2>
                <p>Pix, boleto, vencimentos e histórico de pagamentos.</p>
                {hasModule("public_payment_portal") ? (
                  <Link to="/segunda-via">
                    <Button>Emitir segunda via</Button>
                  </Link>
                ) : (
                  <Button>Ver cobranças</Button>
                )}
              </Card>
            )}

            <Card>
              <FileText size={24} />
              <h2>Documentos</h2>
              <Badge tone="warning">INDISPONÍVEL NA DEMONSTRAÇÃO</Badge>
              <p>Contratos, termos e comprovantes aparecerão após uma sessão autorizada.</p>
              <Link to="/portal?estado=permissao-negada">
                <Button variant="secondary">Ver motivo</Button>
              </Link>
            </Card>
          </section>
        )}
      </div>
    </div>
  );
}

/**
 * Portal do cliente. Na demonstração (VITE_USE_MOCKS=true) e para quem não
 * vende planos, continua a tela fictícia de sempre. Fora da demonstração, a
 * empresa de planos (funeral_assistance ou telemedicine) abre o portal real da
 * família: CPF do titular + código, com sessão curta.
 */
export function PortalPage() {
  const { hasModule } = useTenantRuntime();
  if (!env.useMocks && isFamilyPortalTenant(hasModule)) return <FamilyPortalPage />;
  return <PortalDemoPage />;
}

const invokePortal: PortalInvoke = async (name, options) => {
  const response = await supabase.functions.invoke(name, options);
  return { data: response.data as unknown, error: response.error as unknown };
};

type FamilyStep = "IDENTIFIER" | "OTP" | "VIEW" | "EXPIRED";

function messageOf(error: unknown, fallback: string): string {
  return error instanceof Error && error.message ? error.message : fallback;
}

function isSessionExpired(error: unknown): boolean {
  return error instanceof PortalError && error.kind === "SESSION_EXPIRED";
}

function formatTime(timestamp: number): string {
  return new Date(timestamp).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
}

/** Portal real da família. `api` só é trocado nos testes. */
export function FamilyPortalPage({ api: injectedApi }: { api?: FamilyPortalApi } = {}) {
  const { tenant, hasModule } = useTenantRuntime();
  const tokenMinutes = tenant.publicPaymentPortal?.tokenMinutes ?? 15;
  const api = useMemo(
    () => injectedApi ?? createFamilyPortalApi(invokePortal, tenant.slug),
    [injectedApi, tenant.slug],
  );
  const [step, setStep] = useState<FamilyStep>("IDENTIFIER");
  const [cpf, setCpf] = useState("");
  const [code, setCode] = useState("");
  const [challengeId, setChallengeId] = useState("");
  const [destination, setDestination] = useState("");
  const [token, setToken] = useState("");
  const [expiresAt, setExpiresAt] = useState<number | null>(null);
  const [overview, setOverview] = useState<FamilyPortalOverview | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [info, setInfo] = useState<string | null>(null);
  const [links, setLinks] = useState<Record<string, string>>({});
  const [opening, setOpening] = useState<string | null>(null);

  const clearSession = useCallback(() => {
    setToken("");
    setExpiresAt(null);
    setOverview(null);
    setLinks({});
    setOpening(null);
    setCode("");
  }, []);

  const expire = useCallback(() => {
    clearSession();
    setError(null);
    setInfo(null);
    setStep("EXPIRED");
  }, [clearSession]);

  const fail = useCallback(
    (caught: unknown, fallback: string) => {
      if (isSessionExpired(caught)) {
        expire();
        return;
      }
      setError(messageOf(caught, fallback));
    },
    [expire],
  );

  // A sessão é curta: quando vence, os dados somem da tela.
  useEffect(() => {
    if (!expiresAt) return;
    const timer = window.setTimeout(expire, Math.max(0, expiresAt - Date.now()));
    return () => window.clearTimeout(timer);
  }, [expire, expiresAt]);

  async function requestCode(resend = false) {
    const digits = onlyDigits(cpf);
    if (digits.length !== 11 || !isValidCpf(digits)) {
      setError("Confira o CPF. Ele tem 11 números.");
      return;
    }
    setError(null);
    setInfo(null);
    setLoading(true);
    try {
      const result = await api.requestCode(digits);
      if (!result.challengeId) {
        setInfo(
          "Se este CPF estiver cadastrado, você vai receber um código em instantes. Confira o WhatsApp ou o e-mail.",
        );
        return;
      }
      setChallengeId(result.challengeId);
      setDestination(result.destinationMasked);
      setCode("");
      if (resend) setInfo("Mandamos um novo código.");
      setStep("OTP");
    } catch (caught) {
      fail(caught, "Não foi possível mandar o código. Tente de novo.");
    } finally {
      setLoading(false);
    }
  }

  async function verifyCode() {
    if (!/^\d{6}$/.test(code)) {
      setError("O código tem 6 números.");
      return;
    }
    setError(null);
    setInfo(null);
    setLoading(true);
    try {
      const session = await api.verifyCode(challengeId, code, tokenMinutes);
      const data = await api.overview(session.token);
      setToken(session.token);
      setExpiresAt(session.expiresAt);
      setOverview(data);
      setLinks({});
      setStep("VIEW");
    } catch (caught) {
      fail(caught, "Código incorreto. Confira e tente de novo.");
    } finally {
      setLoading(false);
    }
  }

  async function openLink(key: string, load: () => Promise<string>) {
    setError(null);
    setOpening(key);
    try {
      const url = await load();
      setLinks((current) => ({ ...current, [key]: url }));
    } catch (caught) {
      fail(caught, "Não foi possível abrir agora. Tente de novo.");
    } finally {
      setOpening(null);
    }
  }

  function leave() {
    clearSession();
    setCpf("");
    setChallengeId("");
    setError(null);
    setInfo(null);
    setStep("IDENTIFIER");
  }

  return (
    <div className="public-page">
      <div className="portal-page">
        <header className="portal-header">
          <div>
            <p className="eyebrow">PORTAL DO CLIENTE</p>
            <h1>{tenant.branding.shortName}</h1>
            <p>Seu plano, sua família e suas mensalidades em um só lugar.</p>
          </div>
          {step === "VIEW" && (
            <Button variant="secondary" onClick={leave}>
              Sair
            </Button>
          )}
        </header>

        {error && (
          <div className="demo-warning" role="alert">
            {error}
          </div>
        )}
        {info && (
          <div className="demo-warning" role="status">
            {info}
          </div>
        )}

        {step === "IDENTIFIER" && (
          <Card
            title="Entrar no portal"
            description="Digite o CPF do titular do plano. Vamos mandar um código para o WhatsApp ou o e-mail cadastrado."
          >
            <form
              onSubmit={(event: FormEvent<HTMLFormElement>) => {
                event.preventDefault();
                void requestCode();
              }}
              noValidate
            >
              <Field
                label="CPF do titular"
                hint="Só os números. Os pontos e o traço aparecem sozinhos."
              >
                <input
                  name="cpf"
                  inputMode="numeric"
                  autoComplete="off"
                  placeholder="000.000.000-00"
                  maxLength={14}
                  value={cpf}
                  onChange={(event) => setCpf(formatCpfCnpj(event.target.value).slice(0, 14))}
                />
              </Field>
              <Button type="submit" disabled={loading}>
                {loading ? "Enviando código..." : "Receber código"}
              </Button>
            </form>
          </Card>
        )}

        {step === "OTP" && (
          <Card
            title="Digite o código"
            description={`Mandamos um código de 6 números para ${destination}.`}
          >
            <form
              onSubmit={(event: FormEvent<HTMLFormElement>) => {
                event.preventDefault();
                void verifyCode();
              }}
              noValidate
            >
              <Field label="Código de acesso">
                <input
                  name="code"
                  inputMode="numeric"
                  autoComplete="one-time-code"
                  maxLength={6}
                  value={code}
                  onChange={(event) => setCode(onlyDigits(event.target.value).slice(0, 6))}
                />
              </Field>
              <Button type="submit" disabled={loading}>
                {loading ? "Entrando..." : "Entrar"}
              </Button>{" "}
              <Button variant="secondary" disabled={loading} onClick={() => void requestCode(true)}>
                Mandar outro código
              </Button>{" "}
              <Button
                variant="ghost"
                disabled={loading}
                onClick={() => {
                  setError(null);
                  setInfo(null);
                  setStep("IDENTIFIER");
                }}
              >
                Voltar
              </Button>
            </form>
          </Card>
        )}

        {step === "EXPIRED" && (
          <Card title="Sua sessão terminou">
            <p>
              Por segurança, o acesso dura poucos minutos. Entre de novo com o CPF e um novo código.
            </p>
            <Button onClick={leave}>Entrar de novo</Button>
          </Card>
        )}

        {step === "VIEW" && overview && (
          <FamilyOverview
            overview={overview}
            expiresAt={expiresAt}
            showSecondCopy={hasModule("public_payment_portal")}
            showTelemedicine={hasModule("telemedicine")}
            links={links}
            opening={opening}
            onContract={(contractId) =>
              void openLink(`contract:${contractId}`, () => api.contractLink(token, contractId))
            }
            onTelemedicine={(memberId) =>
              void openLink(`tele:${memberId}`, () => api.telemedicineLink(token, memberId))
            }
          />
        )}
      </div>
    </div>
  );
}

function FamilyOverview({
  overview,
  expiresAt,
  showSecondCopy,
  showTelemedicine,
  links,
  opening,
  onContract,
  onTelemedicine,
}: {
  overview: FamilyPortalOverview;
  expiresAt: number | null;
  showSecondCopy: boolean;
  showTelemedicine: boolean;
  links: Record<string, string>;
  opening: string | null;
  onContract: (contractId: string) => void;
  onTelemedicine: (memberId: string) => void;
}) {
  const { open, paid } = splitInstallments(overview.installments);

  return (
    <>
      <p>
        Olá{overview.family.holderName ? `, ${overview.family.holderName}` : ""}.{" "}
        {expiresAt && <span>Sessão segura até {formatTime(expiresAt)}.</span>}
      </p>

      <section className="portal-grid" aria-label="Planos">
        {overview.plans.length === 0 && (
          <Card>
            <EmptyState
              title="Nenhum plano encontrado"
              description="Se você contratou há pouco, fale com a equipe para conferir o cadastro."
            />
          </Card>
        )}
        {overview.plans.map((plan) => {
          const status = planStatusLabel(plan.status);
          const contractKey = plan.contract ? `contract:${plan.contract.id}` : "";
          return (
            <Card key={plan.subscriptionId}>
              <h2>{plan.productName}</h2>
              <p>{productLabel(plan.productCode)}</p>
              <Badge tone={status.tone}>{status.text}</Badge>
              <p>
                Carência do plano:{" "}
                {waitingPeriodText(plan.waitingPeriodEndsAt, plan.inWaitingPeriod)}
              </p>
              {plan.benefits.length > 0 && (
                <ul aria-label={`Benefícios de ${plan.productName}`}>
                  {plan.benefits.map((benefit) => (
                    <li key={benefit.code}>
                      <strong>{benefit.name}</strong>
                      {benefit.included
                        ? ` · ${waitingPeriodText(benefit.waitingPeriodEndsAt, benefit.inWaitingPeriod)}`
                        : " · Não incluído no seu plano"}
                    </li>
                  ))}
                </ul>
              )}
              {plan.contract && (
                <div>
                  <p>Contrato {plan.contract.number}</p>
                  {!plan.contract.hasDocument ? (
                    <p>O contrato assinado ainda não está disponível aqui. Peça à equipe.</p>
                  ) : links[contractKey] ? (
                    <p>
                      <a href={links[contractKey]} target="_blank" rel="noopener noreferrer">
                        Abrir contrato (PDF)
                      </a>{" "}
                      · o link vale por 2 minutos.
                    </p>
                  ) : (
                    <Button
                      variant="secondary"
                      disabled={opening === contractKey}
                      onClick={() => plan.contract && onContract(plan.contract.id)}
                    >
                      {opening === contractKey ? "Preparando..." : "Ver contrato (PDF)"}
                    </Button>
                  )}
                </div>
              )}
            </Card>
          );
        })}
      </section>

      <Card title="Pessoas cobertas" description="Titular e dependentes do plano.">
        {overview.people.length === 0 ? (
          <EmptyState
            title="Ninguém cadastrado ainda"
            description="Fale com a equipe para incluir as pessoas."
          />
        ) : (
          <div className="table-scroll">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Nome</th>
                  <th>Parentesco</th>
                  <th>Situação</th>
                  <th>Carência</th>
                </tr>
              </thead>
              <tbody>
                {overview.people.map((person) => {
                  const waiting = person.coverages.find((coverage) => coverage.inWaitingPeriod);
                  return (
                    <tr key={person.personId}>
                      <td>{person.name}</td>
                      <td>{relationshipLabel(person.relationship, person.isHolder)}</td>
                      <td>
                        {person.coverages.length === 0
                          ? "Sem cobertura"
                          : person.coverages
                              .map(
                                (coverage) =>
                                  `${productLabel(coverage.productCode)}: ${memberStatusLabel(coverage.status).text}`,
                              )
                              .join(" · ")}
                      </td>
                      <td>
                        {waiting
                          ? waitingPeriodText(waiting.waitingPeriodEndsAt, true)
                          : person.coverages.length
                            ? "Liberado"
                            : "—"}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      <Card title="Mensalidades" description="O que está em aberto e o que já foi pago.">
        <h3>Em aberto</h3>
        {open.length === 0 ? (
          <p>Nenhuma mensalidade em aberto.</p>
        ) : (
          <ul aria-label="Mensalidades em aberto">
            {open.map((item) => {
              const label = installmentStatusLabel(item.status);
              return (
                <li key={item.id}>
                  <strong>{formatDate(item.dueDate)}</strong> · {formatCents(item.balanceCents)} ·{" "}
                  <Badge tone={label.tone}>{label.text}</Badge>
                </li>
              );
            })}
          </ul>
        )}
        {open.length > 0 && showSecondCopy && (
          <Link to="/segunda-via">
            <Button>Pagar com Pix ou boleto (segunda via)</Button>
          </Link>
        )}
        <h3>Pagas</h3>
        {paid.length === 0 ? (
          <p>Nenhum pagamento registrado ainda.</p>
        ) : (
          <ul aria-label="Mensalidades pagas">
            {paid.map((item) => (
              <li key={item.id}>
                <strong>{formatDate(item.dueDate)}</strong> · {formatCents(item.paidCents)} · Paga
              </li>
            ))}
          </ul>
        )}
      </Card>

      {showTelemedicine && (
        <Card
          title="Telemedicina"
          description="Consulta com médico pelo celular, para quem está no plano."
        >
          {overview.telemedicine.length === 0 ? (
            <p>O acesso aparece aqui quando o cadastro estiver liberado.</p>
          ) : (
            <ul aria-label="Acesso à telemedicina">
              {overview.telemedicine.map((item) => {
                const label = telemedicineStatusLabel(item.status);
                const key = `tele:${item.memberId}`;
                return (
                  <li key={item.memberId}>
                    <strong>{item.personName}</strong> ·{" "}
                    <Badge tone={label.tone}>{label.text}</Badge>{" "}
                    {!item.accessAvailable ? (
                      <span>O acesso aparece aqui quando o cadastro estiver liberado.</span>
                    ) : links[key] ? (
                      <a href={links[key]} target="_blank" rel="noopener noreferrer">
                        Abrir telemedicina
                      </a>
                    ) : (
                      <Button
                        variant="secondary"
                        disabled={opening === key}
                        onClick={() => onTelemedicine(item.memberId)}
                      >
                        {opening === key ? "Preparando..." : "Acessar telemedicina"}
                      </Button>
                    )}
                  </li>
                );
              })}
            </ul>
          )}
        </Card>
      )}
    </>
  );
}

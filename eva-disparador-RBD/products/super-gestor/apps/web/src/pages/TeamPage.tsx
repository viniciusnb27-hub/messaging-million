import { Plus, UserRound } from "lucide-react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useMemo, useState } from "react";
import { DataTable } from "../components/DataTable";
import { Badge, Button, Card, EmptyState } from "../components/ui";
import { QueryError, QueryLoading } from "../components/QueryState";
import { useTeamData } from "../hooks/usePlatformData";
import type { TeamListRow } from "../repositories/platform";
import { env } from "../lib/env";
import { subscribeDemoReset } from "../lib/demo-session";
import { useTenantRuntime } from "../config/TenantRuntime";
import {
  MANAGE_PERMISSION_MESSAGE,
  assignSellerSupervisorCommand,
  buildCreateSellerInput,
  createSellerCommand,
  createSellerNotice,
  fetchSalesTeamContext,
  linkSellerAccessCommand,
  newIdempotencyKey,
  salesTeamContextQueryKey,
  setSellerStatusCommand,
  transferSellerPortfolioCommand,
  updateSellerCommand,
  validateConnectedSeller,
  type SellerTeamRole,
  type UpdateSellerInput,
} from "../lib/team-commands";

type AccessFilter = "TODOS" | "ATIVO" | "PENDENTE" | "SUSPENSO";

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function accessState(status: string) {
  if (status === "ATIVO") return { label: "Ativa", tone: "success" as const };
  if (status === "INATIVO") return { label: "Suspensa", tone: "danger" as const };
  return { label: "Primeiro acesso pendente", tone: "warning" as const };
}

type SellerForm = {
  name: string;
  email: string;
  team: string;
  supervisor: string;
  // Só no modo conectado.
  referralCode?: string;
  teamRole?: SellerTeamRole;
};
type SellerErrors = Partial<Record<keyof SellerForm, string>>;
type LocalMember = TeamListRow & { supervisorId?: string };

const emptySeller: SellerForm = {
  name: "",
  email: "",
  team: "",
  supervisor: "",
  referralCode: "",
  teamRole: "SELLER",
};

export function toLocalMember(member: TeamListRow, supervisorId?: string): LocalMember {
  return { ...member, supervisorId };
}

export function validateSeller(form: SellerForm): SellerErrors {
  const errors: SellerErrors = {};
  if (form.name.trim().length < 3) errors.name = "Informe o nome completo.";
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(form.email.trim())) {
    errors.email = "Informe um e-mail válido.";
  }
  if (!form.team) errors.team = "Selecione uma equipe.";
  if (!form.supervisor) errors.supervisor = "Selecione um supervisor.";
  return errors;
}

/**
 * Situação para o filtro e os números do topo. Na demonstração depende só do
 * status (igual a antes); conectado, vendedor ativo sem conta de acesso conta
 * como pendente de acesso.
 */
export function memberAccessFilter(member: TeamListRow): Exclude<AccessFilter, "TODOS"> {
  if (member.status === "INATIVO") return "SUSPENSO";
  if (member.status === "ATIVO") return member.accessLinked === false ? "PENDENTE" : "ATIVO";
  return "PENDENTE";
}

/** Selo da coluna Acesso. Na demonstração é o mesmo de antes. */
export function memberAccessState(member: TeamListRow) {
  if (member.sellerStatus === "INACTIVE") return { label: "Desligado", tone: "danger" as const };
  if (member.sellerStatus && member.status === "INATIVO") {
    return { label: "Suspenso", tone: "danger" as const };
  }
  if (member.status === "ATIVO" && member.accessLinked === false) {
    return { label: "Sem conta de acesso", tone: "warning" as const };
  }
  return accessState(member.status);
}

function isSupervisor(member: TeamListRow) {
  return member.role.toLocaleLowerCase("pt-BR").includes("supervisor");
}

function errorMessage(error: unknown, fallback: string) {
  return error instanceof Error && error.message ? error.message : fallback;
}

type RunCommand = <T>(
  key: string,
  action: () => Promise<T>,
  successMessage: (result: T) => string,
) => Promise<boolean>;

export function TeamPage() {
  const query = useTeamData();
  const connected = !env.useMocks;
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const contextQuery = useQuery({
    queryKey: salesTeamContextQueryKey(tenant.slug),
    queryFn: () => fetchSalesTeamContext(tenant.slug),
    enabled: connected,
  });
  const canManage = !connected || contextQuery.data?.canManage === true;
  const [search, setSearch] = useState("");
  const [team, setTeam] = useState("TODAS");
  const [supervisor, setSupervisor] = useState("TODOS");
  const [access, setAccess] = useState<AccessFilter>("TODOS");
  const [showNewSeller, setShowNewSeller] = useState(false);
  const [selectedMemberId, setSelectedMemberId] = useState<string>();
  const [localMembers, setLocalMembers] = useState<LocalMember[] | null>(null);
  const [sellerForm, setSellerForm] = useState<SellerForm>(emptySeller);
  const [sellerErrors, setSellerErrors] = useState<SellerErrors>({});
  const [formNotice, setFormNotice] = useState("");
  const [createKey, setCreateKey] = useState(newIdempotencyKey);
  const [pendingAction, setPendingAction] = useState<string | null>(null);
  const [profileNotice, setProfileNotice] = useState("");
  const [profileError, setProfileError] = useState("");
  useEffect(() => {
    if (env.useMocks && query.data && localMembers === null) {
      const firstSupervisor = query.data.find((member) =>
        member.role.toLocaleLowerCase("pt-BR").includes("supervisor"),
      );
      setLocalMembers(
        query.data.map((member) =>
          toLocalMember(
            member,
            member.role.toLocaleLowerCase("pt-BR").includes("supervisor")
              ? undefined
              : firstSupervisor?.id,
          ),
        ),
      );
    }
  }, [localMembers, query.data]);
  useEffect(
    () =>
      subscribeDemoReset(() => {
        setLocalMembers(null);
        setSelectedMemberId(undefined);
        setShowNewSeller(false);
        setSellerForm(emptySeller);
        setSellerErrors({});
        setFormNotice("");
        setSearch("");
        setTeam("TODAS");
        setSupervisor("TODOS");
        setAccess("TODOS");
      }),
    [],
  );
  useEffect(() => {
    setProfileNotice("");
    setProfileError("");
  }, [selectedMemberId]);
  const allRows: LocalMember[] =
    localMembers ?? (query.data ?? []).map((member) => toLocalMember(member, member.supervisorId));
  const teams = useMemo(() => [...new Set(allRows.map((member) => member.team))], [allRows]);
  const teamOptions = useMemo(
    () =>
      [
        ...new Set([
          ...(contextQuery.data?.teams ?? []).map((item) => item.name),
          ...allRows.map((member) => member.teamName ?? "").filter(Boolean),
        ]),
      ].sort((left, right) => left.localeCompare(right, "pt-BR")),
    [allRows, contextQuery.data],
  );
  const supervisors = useMemo(
    () => allRows.filter((member) => member.role.toLocaleLowerCase("pt-BR").includes("supervisor")),
    [allRows],
  );
  const rows = useMemo(() => {
    const term = search.trim().toLocaleLowerCase("pt-BR");
    return allRows.filter((member) => {
      const searchable = [member.name, member.role, member.team, member.referral]
        .join(" ")
        .toLocaleLowerCase("pt-BR");
      const normalizedAccess = memberAccessFilter(member);
      const selectedSupervisor = allRows.find((row) => row.id === supervisor);
      return (
        (!term || searchable.includes(term)) &&
        (team === "TODAS" || member.team === team) &&
        (supervisor === "TODOS" || member.supervisorId === selectedSupervisor?.id) &&
        (access === "TODOS" || normalizedAccess === access)
      );
    });
  }, [access, allRows, search, supervisor, team]);

  if (query.isLoading) return <QueryLoading label="Carregando equipe comercial…" />;
  if (query.error) return <QueryError error={query.error} />;
  const active = allRows.filter((member) => member.status === "ATIVO").length;
  const supervisorCount = supervisors.length;
  const pending = allRows.filter((member) => memberAccessFilter(member) === "PENDENTE").length;
  const busy = pendingAction !== null;
  const organizationId = contextQuery.data?.organizationId;

  async function refreshTeam() {
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: ["team"] }),
      queryClient.invalidateQueries({ queryKey: salesTeamContextQueryKey(tenant.slug) }),
    ]);
  }

  const runCommand: RunCommand = async (key, action, successMessage) => {
    setPendingAction(key);
    setProfileNotice("");
    setProfileError("");
    try {
      const result = await action();
      setProfileNotice(successMessage(result));
      await refreshTeam();
      return true;
    } catch (error) {
      setProfileError(errorMessage(error, "Não foi possível concluir a ação."));
      return false;
    } finally {
      setPendingAction(null);
    }
  };

  function updateSellerField<K extends keyof SellerForm>(field: K, value: SellerForm[K]) {
    setSellerForm((current) => ({ ...current, [field]: value }));
    setSellerErrors((current) => ({ ...current, [field]: undefined }));
    setFormNotice("");
  }

  function createSeller() {
    if (!env.useMocks) return;
    const errors = validateSeller(sellerForm);
    if (Object.keys(errors).length > 0) {
      setSellerErrors(errors);
      setFormNotice("Revise os campos destacados antes de salvar.");
      return;
    }
    const newSeller: LocalMember = {
      id: `fake-seller-${Date.now()}`,
      name: sellerForm.name.trim(),
      role: "Vendedor",
      team: sellerForm.team,
      referral: `DEMO${String(allRows.length + 1).padStart(2, "0")}`,
      sales: 0,
      status: "PENDENTE",
      supervisorId: sellerForm.supervisor,
    };
    setLocalMembers([...allRows, newSeller]);
    setSelectedMemberId(newSeller.id);
    setSellerForm(emptySeller);
    setSellerErrors({});
    setFormNotice(
      "Vendedor criado somente nesta demonstração local. Nenhuma credencial temporária foi exibida ou armazenada.",
    );
  }

  async function createConnectedSeller() {
    if (!canManage) {
      setFormNotice(MANAGE_PERMISSION_MESSAGE);
      return;
    }
    const form = {
      name: sellerForm.name,
      email: sellerForm.email,
      team: sellerForm.team,
      supervisor: sellerForm.supervisor,
      referralCode: sellerForm.referralCode ?? "",
      teamRole: sellerForm.teamRole ?? "SELLER",
    };
    const errors = validateConnectedSeller(form);
    if (Object.keys(errors).length > 0) {
      setSellerErrors(errors);
      setFormNotice("Revise os campos destacados antes de salvar.");
      return;
    }
    if (!organizationId) {
      setFormNotice("Não foi possível identificar a empresa. Recarregue a página e tente de novo.");
      return;
    }
    setPendingAction("create");
    setFormNotice("");
    try {
      const result = await createSellerCommand(
        buildCreateSellerInput(organizationId, form, createKey),
      );
      setSellerForm(emptySeller);
      setSellerErrors({});
      setCreateKey(newIdempotencyKey());
      setFormNotice(createSellerNotice(result));
      await refreshTeam();
      if (result.sellerId) setSelectedMemberId(result.sellerId);
    } catch (error) {
      setFormNotice(errorMessage(error, "Não foi possível cadastrar o vendedor."));
    } finally {
      setPendingAction(null);
    }
  }

  function toggleSuspension(memberId: string) {
    if (connected) {
      const member = allRows.find((row) => row.id === memberId);
      if (!member) return;
      const reactivate = member.status === "INATIVO";
      void runCommand(
        "status",
        () =>
          setSellerStatusCommand({
            sellerId: memberId,
            status: reactivate ? "ACTIVE" : "SUSPENDED",
          }),
        () =>
          reactivate
            ? "Vendedor reativado. Ele volta a aparecer no cadastro de clientes."
            : "Vendedor suspenso. Ele não aparece para novos clientes; a carteira continua com ele.",
      );
      return;
    }
    if (!env.useMocks) return;
    setLocalMembers(
      allRows.map((member) =>
        member.id === memberId
          ? { ...member, status: member.status === "INATIVO" ? "ATIVO" : "INATIVO" }
          : member,
      ),
    );
  }

  function assignSupervisor(memberId: string, supervisorId: string) {
    if (connected) {
      void runCommand(
        "supervisor",
        () =>
          assignSellerSupervisorCommand({
            sellerId: memberId,
            supervisorSellerId: supervisorId || null,
          }),
        () => (supervisorId ? "Supervisor atualizado." : "Supervisor retirado."),
      );
      return;
    }
    if (!env.useMocks) return;
    setLocalMembers(
      allRows.map((member) => (member.id === memberId ? { ...member, supervisorId } : member)),
    );
  }

  const connectedRole = sellerForm.teamRole ?? "SELLER";

  return (
    <div className="page-stack">
      <section className="page-heading-row">
        <div>
          <p className="eyebrow">OPERAÇÃO COMERCIAL</p>
          <h2>Equipe comercial</h2>
          <p className="muted">
            Acompanhe pessoas, equipes e carteiras com o acesso de cada vendedor.
          </p>
        </div>
        <Button
          onClick={() => setShowNewSeller((current) => !current)}
          disabled={connected && !canManage}
        >
          <Plus size={16} /> Novo vendedor
        </Button>
      </section>
      <div className="inline-notice" role="note">
        <UserRound size={18} />
        <div>
          <strong>{env.useMocks ? "Demonstração segura" : "Equipe conectada ao banco"}</strong>
          <span>
            {env.useMocks
              ? "Cadastros, atribuições e suspensões ficam somente nesta sessão e usam dados fictícios."
              : contextQuery.error
                ? `Não foi possível conferir sua permissão: ${errorMessage(contextQuery.error, "erro desconhecido")}`
                : canManage
                  ? "Cadastros, supervisores, suspensões e transferências de carteira ficam gravados, com registro de auditoria."
                  : "Você pode consultar a equipe. Só o administrador ou o gestor comercial faz alterações."}
          </span>
        </div>
      </div>
      <section className="metric-grid metric-grid-four" aria-label="Resumo da equipe comercial">
        <article className="metric-card">
          <span>Equipe cadastrada</span>
          <strong>{allRows.length}</strong>
          <small>Vendedores e supervisão</small>
        </article>
        <article className="metric-card">
          <span>{connected ? "Vendedores ativos" : "Acessos ativos"}</span>
          <strong>{active}</strong>
          <small>{connected ? "Disponíveis no cadastro de clientes" : "Prontos para operar"}</small>
        </article>
        <article className="metric-card">
          <span>Supervisores</span>
          <strong>{supervisorCount}</strong>
          <small>Gestão de equipe</small>
        </article>
        <article className="metric-card">
          <span>{connected ? "Sem conta de acesso" : "Primeiro acesso"}</span>
          <strong>{pending}</strong>
          <small>{connected ? "Vendem sem entrar no sistema" : "Aguardando ativação"}</small>
        </article>
      </section>
      {showNewSeller && (
        <Card
          title="Novo vendedor"
          description={
            env.useMocks
              ? "No modo demo, o cadastro fica somente nesta sessão do navegador."
              : "O vendedor fica disponível no cadastro de clientes assim que for salvo."
          }
        >
          {connected ? (
            <div className="form-grid">
              <label className="field">
                <span className="field-label">Nome completo</span>
                <input
                  value={sellerForm.name}
                  onChange={(event) => updateSellerField("name", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.name)}
                  placeholder="Nome do vendedor"
                />
                {sellerErrors.name && <span className="field-error">{sellerErrors.name}</span>}
              </label>
              <label className="field">
                <span className="field-label">Código de indicação (opcional)</span>
                <input
                  value={sellerForm.referralCode ?? ""}
                  onChange={(event) => updateSellerField("referralCode", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.referralCode)}
                  placeholder="Gerado automaticamente"
                />
                <span className="field-hint">Vazio gera VEND001, VEND002 e assim por diante.</span>
                {sellerErrors.referralCode && (
                  <span className="field-error">{sellerErrors.referralCode}</span>
                )}
              </label>
              <label className="field">
                <span className="field-label">Função</span>
                <select
                  value={connectedRole}
                  onChange={(event) => {
                    updateSellerField("teamRole", event.target.value as SellerTeamRole);
                    updateSellerField("supervisor", "");
                  }}
                >
                  <option value="SELLER">Vendedor</option>
                  <option value="SUPERVISOR">Supervisor</option>
                </select>
              </label>
              <label className="field">
                <span className="field-label">Equipe (opcional)</span>
                <input
                  value={sellerForm.team}
                  onChange={(event) => updateSellerField("team", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.team)}
                  list="sales-team-options"
                  placeholder="Ex.: Equipe Centro"
                />
                <span className="field-hint">Um nome novo cria a equipe.</span>
                {sellerErrors.team && <span className="field-error">{sellerErrors.team}</span>}
              </label>
              {connectedRole === "SELLER" && (
                <label className="field">
                  <span className="field-label">Supervisor (opcional)</span>
                  <select
                    value={sellerForm.supervisor}
                    onChange={(event) => updateSellerField("supervisor", event.target.value)}
                    aria-invalid={Boolean(sellerErrors.supervisor)}
                  >
                    <option value="">Sem supervisor</option>
                    {supervisors
                      .filter((item) => item.status === "ATIVO")
                      .map((item) => (
                        <option key={item.id} value={item.id}>
                          {item.name}
                        </option>
                      ))}
                  </select>
                  {sellerErrors.supervisor && (
                    <span className="field-error">{sellerErrors.supervisor}</span>
                  )}
                </label>
              )}
              <label className="field">
                <span className="field-label">E-mail da conta de acesso (opcional)</span>
                <input
                  value={sellerForm.email}
                  onChange={(event) => updateSellerField("email", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.email)}
                  type="email"
                  placeholder="vendedor@empresa.com"
                />
                <span className="field-hint">
                  Se a pessoa já tem acesso nesta empresa, o vendedor fica ligado à conta. O e-mail
                  não é guardado no cadastro do vendedor.
                </span>
                {sellerErrors.email && <span className="field-error">{sellerErrors.email}</span>}
              </label>
              <datalist id="sales-team-options">
                {teamOptions.map((item) => (
                  <option key={item} value={item} />
                ))}
              </datalist>
            </div>
          ) : (
            <div className="form-grid">
              <label className="field">
                <span className="field-label">Nome completo</span>
                <input
                  value={sellerForm.name}
                  onChange={(event) => updateSellerField("name", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.name)}
                  placeholder="Nome do vendedor"
                />
                {sellerErrors.name && <span className="field-error">{sellerErrors.name}</span>}
              </label>
              <label className="field">
                <span className="field-label">E-mail de trabalho</span>
                <input
                  value={sellerForm.email}
                  onChange={(event) => updateSellerField("email", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.email)}
                  type="email"
                  placeholder="vendedor@empresa.com"
                />
                {sellerErrors.email && <span className="field-error">{sellerErrors.email}</span>}
              </label>
              <label className="field">
                <span className="field-label">Equipe</span>
                <select
                  value={sellerForm.team}
                  onChange={(event) => updateSellerField("team", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.team)}
                >
                  <option value="" disabled>
                    Selecione uma equipe
                  </option>
                  {teams.map((item) => (
                    <option key={item}>{item}</option>
                  ))}
                </select>
                {sellerErrors.team && <span className="field-error">{sellerErrors.team}</span>}
              </label>
              <label className="field">
                <span className="field-label">Supervisor</span>
                <select
                  value={sellerForm.supervisor}
                  onChange={(event) => updateSellerField("supervisor", event.target.value)}
                  aria-invalid={Boolean(sellerErrors.supervisor)}
                >
                  <option value="" disabled>
                    Selecione um supervisor
                  </option>
                  {supervisors.map((item) => (
                    <option key={item.id} value={item.id}>
                      {item.name}
                    </option>
                  ))}
                </select>
                {sellerErrors.supervisor && (
                  <span className="field-error">{sellerErrors.supervisor}</span>
                )}
              </label>
            </div>
          )}
          {formNotice && (
            <p className="form-status" role="status">
              {formNotice}
            </p>
          )}
          <div className="card-actions">
            <Button
              variant="secondary"
              onClick={() => {
                setShowNewSeller(false);
                setSellerErrors({});
              }}
            >
              Cancelar
            </Button>
            <Button
              onClick={() => (connected ? void createConnectedSeller() : createSeller())}
              disabled={connected && (!canManage || busy)}
            >
              {pendingAction === "create" ? "Salvando…" : "Salvar vendedor"}
            </Button>
          </div>
        </Card>
      )}
      <Card
        title="Vendedores e supervisão"
        description="Use os filtros para localizar uma pessoa ou acompanhar uma carteira específica."
      >
        <div className="toolbar" aria-label="Filtros da equipe">
          <label className="search-box">
            <span className="sr-only">Buscar vendedor</span>
            <input
              value={search}
              onChange={(event) => setSearch(event.target.value)}
              placeholder="Buscar por nome ou código"
            />
          </label>
          <select
            value={team}
            onChange={(event) => setTeam(event.target.value)}
            aria-label="Filtrar por equipe"
          >
            <option value="TODAS">Todas as equipes</option>
            {teams.map((item) => (
              <option key={item}>{item}</option>
            ))}
          </select>
          <select
            value={supervisor}
            onChange={(event) => setSupervisor(event.target.value)}
            aria-label="Filtrar por supervisor"
          >
            <option value="TODOS">Todos os supervisores</option>
            {supervisors.map((item) => (
              <option key={item.id} value={item.id}>
                {item.name}
              </option>
            ))}
          </select>
          <select
            value={access}
            onChange={(event) => setAccess(event.target.value as AccessFilter)}
            aria-label="Filtrar por acesso"
          >
            <option value="TODOS">Todos os acessos</option>
            <option value="ATIVO">Acessos ativos</option>
            <option value="PENDENTE">
              {connected ? "Sem conta de acesso" : "Primeiro acesso pendente"}
            </option>
            <option value="SUSPENSO">Acessos suspensos</option>
          </select>
        </div>
        {rows.length === 0 ? (
          <EmptyState
            title="Nenhum vendedor encontrado"
            description="Ajuste os filtros ou cadastre o primeiro vendedor da equipe."
          />
        ) : (
          <DataTable
            rows={rows}
            getKey={(member) => member.id}
            columns={[
              {
                key: "seller",
                header: "Pessoa",
                render: (member) => (
                  <div>
                    <strong>{member.name}</strong>
                    <div className="muted">{member.role}</div>
                  </div>
                ),
              },
              { key: "team", header: "Equipe", render: (member) => member.team },
              {
                key: "supervisor",
                header: "Supervisor",
                render: (member) =>
                  member.role.toLocaleLowerCase("pt-BR").includes("supervisor")
                    ? "—"
                    : (supervisors.find((item) => item.id === member.supervisorId)?.name ??
                      member.supervisorName ??
                      "Não atribuído"),
              },
              {
                key: "portfolio",
                header: "Carteira",
                render: (member) =>
                  member.portfolioCount === undefined
                    ? `${member.sales} vendas no mês`
                    : `${member.sales} vendas no mês · ${member.portfolioCount} clientes`,
              },
              {
                key: "access",
                header: "Acesso",
                render: (member) => {
                  const state = memberAccessState(member);
                  return <Badge tone={state.tone}>{state.label}</Badge>;
                },
              },
              {
                key: "action",
                header: "Ação",
                render: (member) => (
                  <Button variant="ghost" onClick={() => setSelectedMemberId(member.id)}>
                    <UserRound size={15} /> Ver perfil
                  </Button>
                ),
              },
            ]}
          />
        )}
      </Card>
      {selectedMemberId &&
        (() => {
          const member = allRows.find((row) => row.id === selectedMemberId);
          if (!member) return null;
          const state = memberAccessState(member);
          const supervisorOptions = connected
            ? supervisors.filter(
                (item) => item.status === "ATIVO" || item.id === member.supervisorId,
              )
            : supervisors;
          return (
            <Card
              title={`Perfil · ${member.name}`}
              description="Resumo operacional da pessoa e da carteira."
            >
              <div className="three-feature-grid">
                <div className="feature-item">
                  <strong>Equipe</strong>
                  <p>{member.team}</p>
                </div>
                <div className="feature-item">
                  <strong>Perfil de acesso</strong>
                  <p>
                    {member.role} · <Badge tone={state.tone}>{state.label}</Badge>
                  </p>
                </div>
                <div className="feature-item">
                  <strong>Carteira</strong>
                  <p>
                    {member.sales} vendas no mês · código {member.referral}
                    {member.portfolioCount !== undefined &&
                      ` · ${member.portfolioCount} clientes na carteira`}
                  </p>
                </div>
              </div>
              {member.role.toLocaleLowerCase("pt-BR").includes("supervisor") ? null : (
                <label className="field">
                  <span className="field-label">Supervisor responsável</span>
                  <select
                    value={member.supervisorId ?? ""}
                    onChange={(event) => assignSupervisor(member.id, event.target.value)}
                    disabled={connected ? !canManage || busy : !env.useMocks}
                  >
                    <option value="">Não atribuído</option>
                    {supervisorOptions.map((item) => (
                      <option key={item.id} value={item.id}>
                        {item.name}
                      </option>
                    ))}
                  </select>
                  <span className="field-hint">
                    {connected
                      ? "A troca fica gravada e entra na auditoria."
                      : "A atribuição de demonstração altera apenas a carteira desta sessão."}
                  </span>
                </label>
              )}
              {connected && (
                <ConnectedSellerActions
                  key={member.id}
                  member={member}
                  rows={allRows}
                  teamOptions={teamOptions}
                  canManage={canManage}
                  busy={busy}
                  run={runCommand}
                />
              )}
              {profileNotice && (
                <p className="form-status" role="status">
                  {profileNotice}
                </p>
              )}
              {profileError && (
                <p className="field-error" role="alert">
                  {profileError}
                </p>
              )}
              <div className="card-actions">
                <Button
                  variant="secondary"
                  onClick={() => toggleSuspension(member.id)}
                  disabled={connected ? !canManage || busy : !env.useMocks}
                >
                  {connected
                    ? member.status === "INATIVO"
                      ? "Reativar vendedor"
                      : "Suspender vendedor"
                    : member.status === "INATIVO"
                      ? "Reativar acesso"
                      : "Suspender acesso"}
                </Button>
                <Button variant="secondary" onClick={() => setSelectedMemberId(undefined)}>
                  Fechar perfil
                </Button>
              </div>
            </Card>
          );
        })()}
    </div>
  );
}

/** Editar cadastro, transferir carteira e conta de acesso (só com banco conectado). */
function ConnectedSellerActions({
  member,
  rows,
  teamOptions,
  canManage,
  busy,
  run,
}: {
  member: LocalMember;
  rows: LocalMember[];
  teamOptions: string[];
  canManage: boolean;
  busy: boolean;
  run: RunCommand;
}) {
  const [name, setName] = useState(member.name);
  const [referralCode, setReferralCode] = useState(member.referral);
  const [teamName, setTeamName] = useState(member.teamName ?? "");
  const [teamRole, setTeamRole] = useState<SellerTeamRole>(
    member.teamRole ?? (isSupervisor(member) ? "SUPERVISOR" : "SELLER"),
  );
  const [transferTarget, setTransferTarget] = useState("");
  const [confirmTransfer, setConfirmTransfer] = useState(false);
  const [accessEmail, setAccessEmail] = useState("");
  const locked = !canManage || busy;
  const portfolio = member.portfolioCount ?? 0;
  const targets = rows.filter((row) => row.id !== member.id && row.status === "ATIVO");
  const target = targets.find((row) => row.id === transferTarget);

  function saveProfile() {
    const input: UpdateSellerInput = { sellerId: member.id };
    if (name.trim() !== member.name) input.fullName = name.trim();
    if (referralCode.trim().toUpperCase() !== member.referral.toUpperCase()) {
      input.referralCode = referralCode.trim().toUpperCase();
    }
    if (teamName.trim() !== (member.teamName ?? "")) input.teamName = teamName.trim();
    if (teamRole !== (member.teamRole ?? "SELLER")) input.teamRole = teamRole;
    if (Object.keys(input).length === 1) return;
    void run(
      "update",
      () => updateSellerCommand(input),
      (result) => (result.changed === false ? "Nada mudou no cadastro." : "Cadastro atualizado."),
    );
  }

  function transferPortfolio() {
    if (!target) return;
    void run(
      "transfer",
      () => transferSellerPortfolioCommand({ fromSellerId: member.id, toSellerId: target.id }),
      (result) =>
        result.transferredCount === 1
          ? `1 cliente transferido para ${target.name}.`
          : `${result.transferredCount} clientes transferidos para ${target.name}.`,
    ).then((ok) => {
      if (ok) {
        setConfirmTransfer(false);
        setTransferTarget("");
      }
    });
  }

  function linkAccess() {
    const email = accessEmail.trim();
    if (!EMAIL_PATTERN.test(email)) return;
    void run(
      "access",
      () => linkSellerAccessCommand({ sellerId: member.id, email }),
      () => "Conta de acesso ligada ao vendedor.",
    ).then((ok) => {
      if (ok) setAccessEmail("");
    });
  }

  function unlinkAccess() {
    void run(
      "access",
      () => linkSellerAccessCommand({ sellerId: member.id, unlink: true }),
      () => "Conta de acesso desligada do vendedor. O login da pessoa não foi alterado.",
    );
  }

  return (
    <div aria-label="Ações do vendedor">
      <p className="eyebrow">CADASTRO</p>
      <div className="form-grid">
        <label className="field">
          <span className="field-label">Nome completo</span>
          <input value={name} onChange={(event) => setName(event.target.value)} disabled={locked} />
        </label>
        <label className="field">
          <span className="field-label">Código de indicação</span>
          <input
            value={referralCode}
            onChange={(event) => setReferralCode(event.target.value)}
            disabled={locked}
          />
        </label>
        <label className="field">
          <span className="field-label">Equipe</span>
          <input
            value={teamName}
            onChange={(event) => setTeamName(event.target.value)}
            list="sales-team-profile-options"
            placeholder="Sem equipe"
            disabled={locked}
          />
          <datalist id="sales-team-profile-options">
            {teamOptions.map((item) => (
              <option key={item} value={item} />
            ))}
          </datalist>
        </label>
        <label className="field">
          <span className="field-label">Função</span>
          <select
            value={teamRole}
            onChange={(event) => setTeamRole(event.target.value as SellerTeamRole)}
            disabled={locked}
          >
            <option value="SELLER">Vendedor</option>
            <option value="SUPERVISOR">Supervisor</option>
          </select>
        </label>
      </div>
      <div className="card-actions">
        <Button variant="secondary" onClick={saveProfile} disabled={locked}>
          Salvar alterações
        </Button>
      </div>

      <p className="eyebrow">CARTEIRA</p>
      <label className="field">
        <span className="field-label">Transferir carteira para</span>
        <select
          value={transferTarget}
          onChange={(event) => {
            setTransferTarget(event.target.value);
            setConfirmTransfer(false);
          }}
          disabled={locked || portfolio === 0}
        >
          <option value="">Escolha o vendedor de destino</option>
          {targets.map((item) => (
            <option key={item.id} value={item.id}>
              {item.name}
            </option>
          ))}
        </select>
        <span className="field-hint">
          {portfolio === 0
            ? "Este vendedor não tem clientes na carteira."
            : `Move os ${portfolio} clientes da carteira. Vendas e comissões já lançadas continuam com este vendedor.`}
        </span>
      </label>
      <div className="card-actions">
        {confirmTransfer && target ? (
          <>
            <Button variant="secondary" onClick={() => setConfirmTransfer(false)} disabled={busy}>
              Cancelar
            </Button>
            <Button onClick={transferPortfolio} disabled={locked}>
              Confirmar: {portfolio} clientes para {target.name}
            </Button>
          </>
        ) : (
          <Button
            variant="secondary"
            onClick={() => setConfirmTransfer(true)}
            disabled={locked || portfolio === 0 || !target}
          >
            Transferir carteira
          </Button>
        )}
      </div>

      <p className="eyebrow">CONTA DE ACESSO</p>
      <label className="field">
        <span className="field-label">E-mail de quem já tem acesso nesta empresa</span>
        <input
          value={accessEmail}
          onChange={(event) => setAccessEmail(event.target.value)}
          type="email"
          placeholder="vendedor@empresa.com"
          disabled={locked}
        />
        <span className="field-hint">
          {member.accessLinked
            ? "Este vendedor já está ligado a uma conta de acesso."
            : "Sem conta de acesso. Vende normalmente; a conta pode ser ligada quando a pessoa receber acesso."}
        </span>
      </label>
      <div className="card-actions">
        <Button
          variant="secondary"
          onClick={linkAccess}
          disabled={locked || !EMAIL_PATTERN.test(accessEmail.trim())}
        >
          Ligar conta
        </Button>
        {member.accessLinked && (
          <Button variant="ghost" onClick={unlinkAccess} disabled={locked}>
            Desligar conta
          </Button>
        )}
      </div>
    </div>
  );
}

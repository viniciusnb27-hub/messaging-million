import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { KeyRound, MailPlus, ShieldCheck } from "lucide-react";
import { useEffect, useState, type FormEvent } from "react";
import { toast } from "sonner";
import { useAuth } from "../auth/AuthProvider";
import { DataTable, type Column } from "../components/DataTable";
import { QueryError, QueryLoading } from "../components/QueryState";
import { Badge, Button, Card, EmptyState, Field } from "../components/ui";
import { useTenantRuntime } from "../config/TenantRuntime";
import { subscribeDemoReset } from "../lib/demo-session";
import { env } from "../lib/env";
import {
  invokeStaffAccess,
  loadStaffAccess,
  memberActions,
  primaryRole,
  resetDemoStaffAccess,
  staffStatusLabels,
  staffStatusTone,
  useCanManageStaffAccess,
  validateInvite,
  type InviteErrors,
  type InviteForm,
  type StaffAccessSnapshot,
  type StaffAction,
  type StaffInvitation,
  type StaffMember,
} from "../lib/staff-access";

const emptyInvite: InviteForm = { fullName: "", email: "", roleCode: "" };

function formatDate(value: string | null): string {
  if (!value) return "—";
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? "—" : date.toLocaleDateString("pt-BR");
}

/** Acessos da equipe: lista, convite, troca de papel, desligar e religar. Só admin. */
export function AcessosEquipePage() {
  const { tenant } = useTenantRuntime();
  const { user } = useAuth();
  const tenantSlug = tenant.slug;
  const permission = useCanManageStaffAccess(tenantSlug, user?.id);
  const queryClient = useQueryClient();
  const queryKey = ["staff-access", "list", tenantSlug];
  const query = useQuery({
    queryKey,
    queryFn: () => loadStaffAccess(tenantSlug),
    enabled: permission.canManage,
  });
  const [form, setForm] = useState<InviteForm>(emptyInvite);
  const [errors, setErrors] = useState<InviteErrors>({});
  const [notice, setNotice] = useState("");
  const [confirming, setConfirming] = useState<string>();

  useEffect(
    () =>
      subscribeDemoReset(() => {
        resetDemoStaffAccess();
        setForm(emptyInvite);
        setErrors({});
        setNotice("");
        setConfirming(undefined);
        void queryClient.invalidateQueries({ queryKey: ["staff-access"] });
      }),
    [queryClient],
  );

  const mutation = useMutation({
    mutationFn: ({ action, payload }: { action: StaffAction; payload: Record<string, unknown> }) =>
      invokeStaffAccess<{ message?: string }>(action, tenantSlug, payload),
    onSuccess: (result, { action }) => {
      setConfirming(undefined);
      const messages: Partial<Record<StaffAction, string>> = {
        "change-role": "Papel atualizado.",
        suspend: "Acesso desligado. A pessoa não entra mais nesta empresa.",
        reactivate: "Acesso religado.",
        "revoke-invitation": "Convite cancelado.",
      };
      if (action === "invite") {
        setForm(emptyInvite);
        setNotice(result?.message ?? "Convite registrado.");
      } else {
        toast.success(messages[action] ?? "Pronto.");
      }
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: (error) => {
      setConfirming(undefined);
      toast.error(error instanceof Error ? error.message : "Não foi possível concluir a operação.");
    },
  });

  if (permission.loading) return <QueryLoading label="Conferindo permissão…" />;
  if (!permission.canManage) {
    return (
      <div className="page-stack">
        <EmptyState
          title="Acesso restrito"
          description="Só administradores da empresa podem ver e alterar os acessos da equipe."
        />
      </div>
    );
  }
  if (query.isLoading) return <QueryLoading label="Carregando acessos da equipe…" />;
  if (query.error) return <QueryError error={query.error} />;
  const snapshot: StaffAccessSnapshot = query.data ?? { members: [], invitations: [], roles: [] };
  const busy = mutation.isPending;

  function updateField<K extends keyof InviteForm>(field: K, value: InviteForm[K]) {
    setForm((current) => ({ ...current, [field]: value }));
    setErrors((current) => ({ ...current, [field]: undefined }));
    setNotice("");
  }

  function submitInvite(event: FormEvent) {
    event.preventDefault();
    const found = validateInvite(form, snapshot.roles);
    setErrors(found);
    if (Object.keys(found).length > 0) return;
    mutation.mutate({
      action: "invite",
      payload: {
        email: form.email.trim(),
        roleCode: form.roleCode,
        fullName: form.fullName.trim() || undefined,
      },
    });
  }

  const memberColumns: Column<StaffMember>[] = [
    {
      key: "name",
      header: "Pessoa",
      render: (member) => (
        <div>
          <strong>{member.fullName}</strong>
          {member.isSelf && <span className="muted-text"> (você)</span>}
          {member.email && <div className="muted-text">{member.email}</div>}
        </div>
      ),
    },
    {
      key: "status",
      header: "Situação",
      render: (member) => (
        <Badge tone={staffStatusTone(member.status)}>{staffStatusLabels[member.status]}</Badge>
      ),
    },
    {
      key: "role",
      header: "Papel",
      render: (member) => {
        const actions = memberActions(member, snapshot);
        const current = primaryRole(member)?.code ?? "";
        if (!actions.canChangeRole) return primaryRole(member)?.name ?? "—";
        // Último administrador ativo: só pode trocar por outro papel de administrador.
        const options = actions.lastAdmin
          ? snapshot.roles.filter((role) => role.isAdmin)
          : snapshot.roles;
        return (
          <select
            aria-label={`Papel de ${member.fullName}`}
            value={current}
            disabled={busy}
            title={
              actions.lastAdmin ? "Único administrador: só papéis de administrador." : undefined
            }
            onChange={(event) =>
              mutation.mutate({
                action: "change-role",
                payload: { membershipId: member.membershipId, roleCode: event.target.value },
              })
            }
          >
            {!current && <option value="">Sem papel</option>}
            {options.map((role) => (
              <option key={role.code} value={role.code}>
                {role.name}
              </option>
            ))}
          </select>
        );
      },
    },
    { key: "joined", header: "Desde", render: (member) => formatDate(member.joinedAt) },
    {
      key: "actions",
      header: "Ações",
      render: (member) => {
        const actions = memberActions(member, snapshot);
        if (actions.canReactivate) {
          return (
            <Button
              variant="secondary"
              disabled={busy}
              onClick={() =>
                mutation.mutate({
                  action: "reactivate",
                  payload: { membershipId: member.membershipId },
                })
              }
            >
              Religar acesso
            </Button>
          );
        }
        if (!actions.canSuspend) {
          return (
            <span className="muted-text">
              {member.isSelf ? "Seu acesso" : actions.lastAdmin ? "Único administrador" : "—"}
            </span>
          );
        }
        if (confirming === member.membershipId) {
          return (
            <div className="card-actions">
              <Button
                disabled={busy}
                onClick={() =>
                  mutation.mutate({
                    action: "suspend",
                    payload: { membershipId: member.membershipId },
                  })
                }
              >
                Confirmar desligamento
              </Button>
              <Button variant="secondary" onClick={() => setConfirming(undefined)}>
                Voltar
              </Button>
            </div>
          );
        }
        return (
          <Button
            variant="secondary"
            disabled={busy}
            onClick={() => setConfirming(member.membershipId)}
          >
            Desligar
          </Button>
        );
      },
    },
  ];

  const invitationColumns: Column<StaffInvitation>[] = [
    { key: "email", header: "E-mail", render: (invitation) => invitation.email },
    { key: "role", header: "Papel", render: (invitation) => invitation.roleName },
    {
      key: "expires",
      header: "Validade",
      render: (invitation) =>
        invitation.expired ? (
          <Badge tone="danger">Expirado</Badge>
        ) : (
          `até ${formatDate(invitation.expiresAt)}`
        ),
    },
    {
      key: "actions",
      header: "Ações",
      render: (invitation) => (
        <Button
          variant="secondary"
          disabled={busy}
          onClick={() =>
            mutation.mutate({
              action: "revoke-invitation",
              payload: { invitationId: invitation.invitationId },
            })
          }
        >
          Cancelar convite
        </Button>
      ),
    },
  ];

  return (
    <div className="page-stack">
      <section className="page-heading-row">
        <div>
          <p className="eyebrow">ADMINISTRAÇÃO</p>
          <h2>Acessos da equipe</h2>
          <p className="muted">
            Convide funcionários, escolha o papel de cada um e desligue quem não deve mais entrar.
          </p>
        </div>
      </section>
      <div className="inline-notice" role="note">
        <ShieldCheck size={18} />
        <div>
          <strong>{env.useMocks ? "Demonstração segura" : "Como funciona"}</strong>
          <span>
            {env.useMocks
              ? "Pessoas e convites são fictícios e ficam só nesta aba. Nenhum e-mail é enviado."
              : "O convite chega por e-mail. A pessoa abre o link, aceita e cria a própria senha (ou usa a que já tem). Ela só aparece na equipe depois de aceitar. Ninguém vê nem envia senha por aqui."}
          </span>
        </div>
      </div>

      <Card
        title="Convidar funcionário"
        description="O link do convite vale por 7 dias. Um convite novo para o mesmo e-mail substitui o anterior. Para quem já está na equipe, use a lista abaixo (trocar papel ou religar acesso)."
      >
        <form onSubmit={submitInvite} noValidate>
          <div className="form-grid">
            <Field label="Nome (opcional)" error={errors.fullName}>
              <input
                value={form.fullName}
                onChange={(event) => updateField("fullName", event.target.value)}
                aria-invalid={Boolean(errors.fullName)}
                autoComplete="off"
              />
            </Field>
            <Field label="E-mail de trabalho" error={errors.email}>
              <input
                type="email"
                value={form.email}
                onChange={(event) => updateField("email", event.target.value)}
                aria-invalid={Boolean(errors.email)}
                autoComplete="off"
                placeholder="nome@empresa.com.br"
              />
            </Field>
            <Field label="Papel" error={errors.roleCode}>
              <select
                value={form.roleCode}
                onChange={(event) => updateField("roleCode", event.target.value)}
                aria-invalid={Boolean(errors.roleCode)}
              >
                <option value="" disabled>
                  Escolha o papel
                </option>
                {snapshot.roles.map((role) => (
                  <option key={role.code} value={role.code}>
                    {role.name}
                    {role.isAdmin ? " (administrador)" : ""}
                  </option>
                ))}
              </select>
            </Field>
          </div>
          {notice && (
            <p className="form-status" role="status">
              {notice}
            </p>
          )}
          <div className="card-actions">
            <Button type="submit" disabled={busy}>
              <MailPlus size={16} /> {busy ? "Enviando…" : "Enviar convite"}
            </Button>
          </div>
        </form>
      </Card>

      <Card title="Equipe" description="Quem tem acesso a esta empresa, com papel e situação.">
        {snapshot.members.length === 0 ? (
          <EmptyState
            title="Ninguém por aqui ainda"
            description="Convide o primeiro funcionário."
          />
        ) : (
          <DataTable
            rows={snapshot.members}
            columns={memberColumns}
            getKey={(member) => member.membershipId}
          />
        )}
      </Card>

      <Card
        title="Convites pendentes"
        description="Convites enviados que a pessoa ainda não aceitou."
        action={<KeyRound size={18} aria-hidden="true" />}
      >
        {snapshot.invitations.length === 0 ? (
          <EmptyState
            title="Nenhum convite pendente"
            description="Os convites enviados aparecem aqui."
          />
        ) : (
          <DataTable
            rows={snapshot.invitations}
            columns={invitationColumns}
            getKey={(invitation) => invitation.invitationId}
          />
        )}
      </Card>
    </div>
  );
}

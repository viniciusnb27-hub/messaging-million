import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Globe, MailPlus, Plus, Power, PowerOff } from "lucide-react";
import { useState, type FormEvent } from "react";
import { Link } from "react-router-dom";
import { toast } from "sonner";
import { DataTable } from "../components/DataTable";
import { QueryError, QueryLoading } from "../components/QueryState";
import { Badge, Button, Card, EmptyState, Field } from "../components/ui";
import {
  domainKindLabels,
  fetchPlatformTenants,
  inviteStateLabels,
  resendOwnerInvite,
  setTenantDomain,
  setTenantEnabled,
  verticalLabels,
  type DomainKind,
  type PlatformTenant,
  type Vertical,
} from "../lib/platform-provisioning";

const TENANTS_KEY = ["platform-tenants"];

function verticalLabel(vertical: string): string {
  return verticalLabels[vertical as Vertical] ?? vertical;
}

function TenantActions({ tenant }: { tenant: PlatformTenant }) {
  const queryClient = useQueryClient();
  const [reason, setReason] = useState("");
  const [hostname, setHostname] = useState("");
  const [kind, setKind] = useState<DomainKind>("APP");
  const [inviteEmail, setInviteEmail] = useState("");

  const refresh = () => queryClient.invalidateQueries({ queryKey: TENANTS_KEY });
  const onError = (error: Error) => toast.error(error.message);

  const toggle = useMutation({
    mutationFn: () => setTenantEnabled(tenant.tenantId, !tenant.enabled, reason.trim()),
    onSuccess: () => {
      toast.success(tenant.enabled ? "Cliente desligado." : "Cliente ligado no registro.");
      setReason("");
      void refresh();
    },
    onError,
  });
  const domain = useMutation({
    mutationFn: (input: { hostname: string; kind: DomainKind; remove: boolean }) =>
      setTenantDomain(tenant.tenantId, input.hostname, input.kind, input.remove),
    onSuccess: (_result, input) => {
      toast.success(input.remove ? "Domínio removido." : "Domínio salvo.");
      setHostname("");
      void refresh();
    },
    onError,
  });
  const invite = useMutation({
    mutationFn: () => resendOwnerInvite(tenant.tenantId, inviteEmail),
    onSuccess: () => {
      toast.success("Convite do dono reemitido por 7 dias.");
      setInviteEmail("");
      void refresh();
    },
    onError,
  });

  const submitToggle = (event: FormEvent) => {
    event.preventDefault();
    if (reason.trim().length < 3) {
      toast.error("Diga o motivo (fica na auditoria).");
      return;
    }
    toggle.mutate();
  };
  const submitDomain = (event: FormEvent) => {
    event.preventDefault();
    if (!hostname.trim()) return;
    domain.mutate({ hostname, kind, remove: false });
  };
  const submitInvite = (event: FormEvent) => {
    event.preventDefault();
    invite.mutate();
  };

  return (
    <Card
      title={tenant.displayName}
      description={`${verticalLabel(tenant.vertical)} · ${tenant.slug}`}
      action={
        <Badge tone={tenant.open ? "success" : tenant.enabled ? "warning" : "neutral"}>
          {tenant.open ? "No ar" : tenant.enabled ? "Ligado (produto desligado)" : "Desligado"}
        </Badge>
      }
    >
      <form className="form-grid" onSubmit={submitToggle}>
        <Field label="Motivo" hint="Obrigatório para ligar ou desligar.">
          <input
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Contrato assinado"
          />
        </Field>
        <div className="card-actions">
          <Button
            type="submit"
            variant={tenant.enabled ? "secondary" : "primary"}
            disabled={toggle.isPending}
          >
            {tenant.enabled ? <PowerOff size={16} /> : <Power size={16} />}
            {tenant.enabled ? "Desligar cliente" : "Ligar cliente"}
          </Button>
        </div>
      </form>

      <h4>Domínios</h4>
      {tenant.domains.length === 0 ? (
        <EmptyState
          title="Sem domínio"
          description="Sem domínio o runtime não encontra este cliente."
        />
      ) : (
        <div className="task-list">
          {tenant.domains.map((item) => (
            <div className="task-item" key={`${item.hostname}-${item.kind}`}>
              <Globe size={17} />
              <div>
                <strong>{item.hostname}</strong>
                <span>
                  {domainKindLabels[item.kind] ?? item.kind}
                  {item.primary ? " · principal" : ""}
                </span>
              </div>
              <Button
                variant="ghost"
                disabled={domain.isPending}
                onClick={() =>
                  domain.mutate({ hostname: item.hostname, kind: item.kind, remove: true })
                }
              >
                Remover
              </Button>
            </div>
          ))}
        </div>
      )}
      <form className="form-grid" onSubmit={submitDomain}>
        <Field label="Novo domínio">
          <input
            value={hostname}
            onChange={(event) => setHostname(event.target.value)}
            placeholder="gestao.cliente.com.br"
          />
        </Field>
        <Field label="Tipo">
          <select value={kind} onChange={(event) => setKind(event.target.value as DomainKind)}>
            {(Object.keys(domainKindLabels) as DomainKind[]).map((value) => (
              <option key={value} value={value}>
                {domainKindLabels[value]}
              </option>
            ))}
          </select>
        </Field>
        <div className="card-actions">
          <Button type="submit" variant="secondary" disabled={domain.isPending}>
            <Globe size={16} /> Salvar domínio
          </Button>
        </div>
      </form>

      <h4>Dono</h4>
      <p>
        {tenant.ownerInvite
          ? `${tenant.ownerInvite.email} · ${inviteStateLabels[tenant.ownerInvite.state]} (validade ${new Date(
              tenant.ownerInvite.expiresAt,
            ).toLocaleDateString("pt-BR")})`
          : "Nenhum convite de dono."}
      </p>
      <form className="form-grid" onSubmit={submitInvite}>
        <Field label="E-mail do dono" hint="Em branco: reemite para o e-mail do último convite.">
          <input
            type="email"
            value={inviteEmail}
            onChange={(event) => setInviteEmail(event.target.value)}
            placeholder={tenant.ownerInvite?.email ?? "dono@cliente.com.br"}
          />
        </Field>
        <div className="card-actions">
          <Button type="submit" variant="secondary" disabled={invite.isPending}>
            <MailPlus size={16} /> Reenviar convite
          </Button>
        </div>
      </form>
    </Card>
  );
}

export function PlatformTenantsPage() {
  const [selectedId, setSelectedId] = useState<string>();
  const query = useQuery({ queryKey: TENANTS_KEY, queryFn: fetchPlatformTenants });
  const tenants = query.data ?? [];
  const selected = tenants.find((tenant) => tenant.tenantId === selectedId);

  return (
    <div className="page-stack">
      <Card
        title="Clientes da plataforma"
        description="Clientes do GestorFlow. Todo cliente novo nasce desligado."
        action={
          <Link to="/yatta/fabrica">
            <Button>
              <Plus size={16} /> Novo cliente
            </Button>
          </Link>
        }
      >
        {query.isLoading ? (
          <QueryLoading />
        ) : query.error ? (
          <QueryError error={query.error} />
        ) : tenants.length === 0 ? (
          <EmptyState title="Nenhum cliente" description="Crie o primeiro pelo assistente." />
        ) : (
          <DataTable
            rows={tenants}
            getKey={(tenant) => tenant.tenantId}
            columns={[
              { key: "name", header: "Cliente", render: (tenant) => tenant.displayName },
              {
                key: "vertical",
                header: "Vertical",
                render: (tenant) => verticalLabel(tenant.vertical),
              },
              {
                key: "domain",
                header: "Domínio",
                render: (tenant) => tenant.domains.find((item) => item.primary)?.hostname ?? "—",
              },
              {
                key: "state",
                header: "Situação",
                render: (tenant) => (
                  <Badge tone={tenant.open ? "success" : tenant.enabled ? "warning" : "neutral"}>
                    {tenant.open ? "No ar" : tenant.enabled ? "Ligado" : "Desligado"}
                  </Badge>
                ),
              },
              {
                key: "owner",
                header: "Dono",
                render: (tenant) =>
                  tenant.ownerInvite ? inviteStateLabels[tenant.ownerInvite.state] : "Sem convite",
              },
              {
                key: "actions",
                header: "",
                render: (tenant) => (
                  <Button variant="ghost" onClick={() => setSelectedId(tenant.tenantId)}>
                    Gerenciar
                  </Button>
                ),
              },
            ]}
          />
        )}
      </Card>
      {selected && <TenantActions key={selected.tenantId} tenant={selected} />}
    </div>
  );
}

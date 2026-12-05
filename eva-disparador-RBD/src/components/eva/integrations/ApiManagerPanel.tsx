import { useMemo, useState } from "react";
import { CircleCheck, Clock3, Copy, KeyRound, Plus, ShieldX } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import { StatusBadge } from "@/components/eva";
import {
  ConfirmAction,
  EmptyDataState,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { toast } from "sonner";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  apiClientStatusLabel,
  apiManagerErrorMessage,
  canAuthorizeApiClient,
  useApiManager,
  validateApiClientDraft,
  type ApiClient,
  type ApiClientDraft,
  type ApiPartner,
  type ApiClientWithSecret,
  type ApiEnvironment,
  type ApiScope,
} from "@/lib/eva/api-manager";

const EMPTY_DRAFT: ApiClientDraft = {
  partnerId: "",
  description: "",
  environment: "sandbox",
  scopes: [],
  expiresAt: null,
};

const ENVIRONMENT_LABEL: Record<ApiEnvironment, string> = {
  sandbox: "Sandbox",
  production: "Produção",
};

function clientStatusTone(client: ApiClient): "success" | "danger" | "warning" {
  if (client.status === "revoked") return "danger";
  if (client.expired) return "warning";
  return client.status === "authorized" ? "success" : "warning";
}

function formatDate(value: string | null) {
  return value ? new Date(value).toLocaleDateString("pt-BR") : "Sem validade";
}

function CreateClientDialog({
  open,
  onOpenChange,
  scopes,
  partners,
  pending,
  creatingPartner,
  onCreatePartner,
  onSubmit,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  scopes: ApiScope[];
  partners: ApiPartner[];
  pending: boolean;
  creatingPartner: boolean;
  onCreatePartner: (name: string) => Promise<ApiPartner | null>;
  onSubmit: (draft: ApiClientDraft) => void;
}) {
  const [draft, setDraft] = useState(EMPTY_DRAFT);
  const [error, setError] = useState<string | null>(null);
  const [newPartner, setNewPartner] = useState<string | null>(null);

  const createPartner = async () => {
    const name = (newPartner ?? "").trim();
    if (name.length < 2) {
      setError("Informe o nome do novo parceiro.");
      return;
    }
    const created = await onCreatePartner(name);
    if (!created) return;
    setDraft((current) => ({ ...current, partnerId: created.id }));
    setNewPartner(null);
    setError(null);
  };
  const groups = useMemo(() => {
    const byProduct = new Map<string, ApiScope[]>();
    scopes.forEach((scope) => {
      byProduct.set(scope.product, [...(byProduct.get(scope.product) ?? []), scope]);
    });
    return [...byProduct.entries()];
  }, [scopes]);

  const toggleScope = (scope: string, checked: boolean) =>
    setDraft((current) => ({
      ...current,
      scopes: checked
        ? [...current.scopes, scope]
        : current.scopes.filter((item) => item !== scope),
    }));

  const submit = () => {
    const problem = validateApiClientDraft(draft);
    setError(problem);
    if (problem) return;
    onSubmit(draft);
    setDraft(EMPTY_DRAFT);
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90vh] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>Gerar credencial</DialogTitle>
          <DialogDescription>
            A credencial nasce sem acesso. Ela só passa a valer depois de autorizada.
          </DialogDescription>
        </DialogHeader>
        <div className="grid gap-4">
          <div className="grid gap-2">
            <Label htmlFor="api-partner">Parceiro</Label>
            <Select
              value={draft.partnerId}
              onValueChange={(value) => setDraft({ ...draft, partnerId: value })}
            >
              <SelectTrigger id="api-partner">
                <SelectValue placeholder="Escolha o parceiro" />
              </SelectTrigger>
              <SelectContent>
                {partners.map((partner) => (
                  <SelectItem key={partner.id} value={partner.id}>
                    {partner.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <p className="text-sm text-muted-foreground">
              Os vínculos ficam no parceiro: credencial nova do mesmo parceiro herda os acessos
              dele.
            </p>
            {newPartner === null ? (
              <Button
                type="button"
                variant="outline"
                size="sm"
                className="justify-self-start"
                onClick={() => setNewPartner("")}
              >
                <Plus className="h-4 w-4" /> Cadastrar novo parceiro
              </Button>
            ) : (
              <div className="grid gap-2 rounded-md border p-3">
                <Label htmlFor="api-new-partner">Nome do novo parceiro</Label>
                <Input
                  id="api-new-partner"
                  value={newPartner}
                  maxLength={160}
                  onChange={(event) => setNewPartner(event.target.value)}
                />
                <p className="text-sm text-muted-foreground">
                  Só cadastre se o parceiro não está na lista. Nome repetido é recusado.
                </p>
                <div className="flex flex-wrap gap-2">
                  <Button
                    type="button"
                    size="sm"
                    disabled={creatingPartner}
                    onClick={() => void createPartner()}
                  >
                    Cadastrar parceiro
                  </Button>
                  <Button
                    type="button"
                    size="sm"
                    variant="ghost"
                    onClick={() => setNewPartner(null)}
                  >
                    Cancelar
                  </Button>
                </div>
              </div>
            )}
          </div>
          <div className="grid gap-2">
            <Label htmlFor="api-description">Para que será usada</Label>
            <Textarea
              id="api-description"
              value={draft.description}
              maxLength={500}
              onChange={(event) => setDraft({ ...draft, description: event.target.value })}
            />
          </div>
          <div className="grid gap-4 sm:grid-cols-2">
            <div className="grid gap-2">
              <Label htmlFor="api-environment">Ambiente</Label>
              <Select
                value={draft.environment}
                onValueChange={(value) =>
                  setDraft({ ...draft, environment: value as ApiEnvironment })
                }
              >
                <SelectTrigger id="api-environment">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="sandbox">Sandbox</SelectItem>
                  <SelectItem value="production">Produção</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="grid gap-2">
              <Label htmlFor="api-expires">Validade (opcional)</Label>
              <Input
                id="api-expires"
                type="date"
                value={draft.expiresAt?.slice(0, 10) ?? ""}
                onChange={(event) =>
                  setDraft({
                    ...draft,
                    expiresAt: event.target.value ? `${event.target.value}T23:59:59-03:00` : null,
                  })
                }
              />
            </div>
          </div>
          <fieldset className="grid gap-3">
            <legend className="text-sm font-medium">Permissões</legend>
            {groups.map(([product, items]) => (
              <div key={product} className="grid gap-2">
                <p className="text-sm text-muted-foreground">{product}</p>
                {items.map((item) => (
                  <div key={item.scope} className="flex min-h-11 items-center gap-3">
                    <Checkbox
                      id={`scope-${item.scope}`}
                      checked={draft.scopes.includes(item.scope)}
                      onCheckedChange={(checked) => toggleScope(item.scope, checked === true)}
                    />
                    <Label htmlFor={`scope-${item.scope}`} className="font-normal">
                      {item.label}
                    </Label>
                  </div>
                ))}
              </div>
            ))}
          </fieldset>
          {error ? (
            <p role="alert" className="text-sm text-destructive">
              {error}
            </p>
          ) : null}
        </div>
        <DialogFooter className="gap-2">
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            Cancelar
          </Button>
          <Button onClick={submit} disabled={pending}>
            Gerar credencial
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function SecretDialog({
  secret,
  onClose,
}: {
  secret: ApiClientWithSecret | null;
  onClose: () => void;
}) {
  const copy = async (value: string) => {
    try {
      await navigator.clipboard.writeText(value);
      toast.success("Copiado");
    } catch {
      toast.error("Não foi possível copiar. Selecione o texto.");
    }
  };
  return (
    <Dialog open={Boolean(secret)}>
      <DialogContent
        className="max-w-[calc(100vw-2rem)] sm:max-w-lg [&>button]:hidden"
        onEscapeKeyDown={(e) => e.preventDefault()}
        onPointerDownOutside={(e) => e.preventDefault()}
      >
        <DialogHeader>
          <DialogTitle>Guarde o segredo agora</DialogTitle>
          <DialogDescription>
            Ele aparece só desta vez e a Eva não consegue mostrar de novo. Entregue ao parceiro por
            canal seguro.
          </DialogDescription>
        </DialogHeader>
        {secret ? (
          <div className="grid gap-4">
            {[
              { id: "api-client-id", label: "Client ID", value: secret.client_id },
              { id: "api-client-secret", label: "Client secret", value: secret.client_secret },
            ].map((field) => (
              <div key={field.id} className="grid gap-2">
                <Label htmlFor={field.id}>{field.label}</Label>
                <div className="flex gap-2">
                  <Input id={field.id} readOnly value={field.value} className="font-mono" />
                  <Button
                    variant="outline"
                    size="icon"
                    className="size-11"
                    aria-label={`Copiar ${field.label}`}
                    onClick={() => copy(field.value)}
                  >
                    <Copy className="h-4 w-4" />
                  </Button>
                </div>
              </div>
            ))}
          </div>
        ) : null}
        <DialogFooter>
          <Button className="min-h-11" onClick={onClose}>
            Já guardei
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

/** Credenciais da Yatta API. Sem cabeçalho de página: vive dentro de Integrações. */
export function ApiManagerPanel() {
  const runtime = useEvaV11Runtime();
  const manager = useApiManager(runtime.data?.empresaId);
  const [creating, setCreating] = useState(false);
  const [secret, setSecret] = useState<ApiClientWithSecret | null>(null);
  const [revoking, setRevoking] = useState<ApiClient | null>(null);
  const [reason, setReason] = useState("");

  const clients = manager.clients.data ?? [];
  const fail = (error: unknown) => toast.error(apiManagerErrorMessage(error));

  const columns: ResponsiveColumn<ApiClient>[] = [
    {
      key: "partner",
      header: "Parceiro",
      primary: true,
      cell: (client) => client.partner_name,
    },
    {
      key: "environment",
      header: "Ambiente",
      cell: (client) => ENVIRONMENT_LABEL[client.environment],
    },
    {
      key: "client",
      header: "Client ID",
      cell: (client) => <span className="break-all font-mono text-xs">{client.client_id}</span>,
    },
    {
      key: "status",
      header: "Situação",
      cell: (client) => (
        <StatusBadge tone={clientStatusTone(client)}>{apiClientStatusLabel(client)}</StatusBadge>
      ),
    },
    {
      key: "scopes",
      header: "Permissões",
      cell: (client) => client.scopes.length,
    },
    { key: "expires", header: "Validade", cell: (client) => formatDate(client.expires_at) },
    {
      key: "actions",
      header: "Ações",
      cell: (client) =>
        client.status === "revoked" ? (
          <span className="text-sm text-muted-foreground">Sem ações</span>
        ) : (
          <div className="flex flex-wrap gap-2">
            {canAuthorizeApiClient(client) ? (
              <ConfirmAction
                trigger={
                  <Button size="sm" className="min-h-11">
                    Autorizar
                  </Button>
                }
                title={`Autorizar ${client.partner_name}?`}
                description={`A credencial passa a valer em ${ENVIRONMENT_LABEL[client.environment]}, com ${client.scopes.length} permissões.`}
                confirmLabel="Autorizar credencial"
                onConfirm={() => manager.authorize.mutate(client.id, { onError: fail })}
              />
            ) : null}
            <ConfirmAction
              trigger={
                <Button size="sm" variant="outline" className="min-h-11">
                  Trocar segredo
                </Button>
              }
              title="Trocar o segredo?"
              description="O segredo atual para de funcionar na hora. O parceiro precisa receber o novo."
              confirmLabel="Trocar segredo"
              destructive
              onConfirm={() =>
                manager.rotate.mutate(client.id, { onSuccess: setSecret, onError: fail })
              }
            />
            <Button
              size="sm"
              variant="outline"
              className="min-h-11"
              onClick={() => setRevoking(client)}
            >
              Revogar
            </Button>
          </div>
        ),
    },
  ];

  const header = (
    <div className="flex flex-wrap items-center justify-between gap-3">
      <p className="text-sm text-muted-foreground">
        Gere e autorize as credenciais dos parceiros da Yatta API.
      </p>
      <Button
        className="min-h-11"
        onClick={() => setCreating(true)}
        disabled={!manager.scopes.data}
      >
        <Plus className="mr-2 h-4 w-4" />
        Gerar credencial
      </Button>
      {manager.scopes.isError ? (
        <div
          role="alert"
          className="flex w-full flex-wrap items-center gap-3 text-sm text-destructive"
        >
          <span>
            Não foi possível carregar as permissões. Tente novamente para gerar credenciais.
          </span>
          <Button
            size="sm"
            variant="outline"
            className="min-h-11"
            onClick={() => manager.scopes.refetch()}
          >
            Tentar novamente
          </Button>
        </div>
      ) : null}
    </div>
  );

  if (runtime.isLoading || manager.clients.isLoading) {
    return (
      <div className="space-y-6">
        {header}
        <LoadingState label="Carregando credenciais" />
      </div>
    );
  }
  if (manager.clients.isError) {
    return (
      <div className="space-y-6">
        {header}
        <ErrorDataState
          message={apiManagerErrorMessage(manager.clients.error)}
          onRetry={() => manager.clients.refetch()}
        />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      {header}
      <KpiGrid>
        <KpiCard label="Credenciais" value={clients.length} icon={KeyRound} />
        <KpiCard
          label="Aguardando autorização"
          value={clients.filter(canAuthorizeApiClient).length}
          icon={Clock3}
          tone="warning"
        />
        <KpiCard
          label="Autorizadas"
          value={clients.filter((c) => c.status === "authorized" && !c.expired).length}
          icon={CircleCheck}
          tone="success"
        />
        <KpiCard
          label="Revogadas"
          value={clients.filter((c) => c.status === "revoked").length}
          icon={ShieldX}
        />
      </KpiGrid>
      <ResponsiveTable
        caption="Credenciais de API"
        columns={columns}
        rows={clients}
        getRowKey={(client) => client.id}
        empty={
          <EmptyDataState
            title="Nenhuma credencial ainda"
            description="Gere a primeira credencial para um parceiro."
            action={<Button onClick={() => setCreating(true)}>Gerar credencial</Button>}
          />
        }
      />
      <CreateClientDialog
        open={creating}
        onOpenChange={setCreating}
        scopes={manager.scopes.data ?? []}
        partners={manager.partners.data ?? []}
        pending={manager.create.isPending}
        creatingPartner={manager.createPartner.isPending}
        onCreatePartner={async (name) => {
          try {
            const created = await manager.createPartner.mutateAsync(name);
            toast.success(`Parceiro ${created.name} cadastrado.`);
            return created;
          } catch (error) {
            fail(error);
            return null;
          }
        }}
        onSubmit={(draft) =>
          manager.create.mutate(draft, {
            onSuccess: (created) => {
              setCreating(false);
              setSecret(created);
            },
            onError: fail,
          })
        }
      />
      <SecretDialog secret={secret} onClose={() => setSecret(null)} />
      <Dialog
        open={Boolean(revoking)}
        onOpenChange={(open) => {
          if (!open) {
            setRevoking(null);
            setReason("");
          }
        }}
      >
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>Revogar credencial</DialogTitle>
            <DialogDescription>
              O acesso de {revoking?.partner_name} acaba de vez. Essa ação não pode ser desfeita.
            </DialogDescription>
          </DialogHeader>
          <div className="grid gap-2">
            <Label htmlFor="api-revoke-reason">Motivo</Label>
            <Textarea
              id="api-revoke-reason"
              value={reason}
              maxLength={500}
              onChange={(event) => setReason(event.target.value)}
            />
          </div>
          <DialogFooter className="gap-2">
            <Button variant="outline" onClick={() => setRevoking(null)}>
              Cancelar
            </Button>
            <Button
              variant="destructive"
              disabled={!reason.trim() || manager.revoke.isPending}
              onClick={() => {
                if (!revoking) return;
                manager.revoke.mutate(
                  { clientId: revoking.id, reason },
                  {
                    onSuccess: () => {
                      setRevoking(null);
                      setReason("");
                    },
                    onError: fail,
                  },
                );
              }}
            >
              <ShieldX className="mr-2 h-4 w-4" />
              Revogar credencial
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

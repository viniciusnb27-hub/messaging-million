import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { History, Info, LifeBuoy, Plus, Power, ServerCog } from "lucide-react";
import { EmptyState, GlassCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { Button } from "@/components/ui/button";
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
import { Textarea } from "@/components/ui/textarea";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { toast } from "sonner";
import {
  SUPPORT_STATUS_LABEL,
  TENANT_STATUS_LABEL,
  createTenant,
  endSupport,
  fetchRegistry,
  fetchSupportSessions,
  fetchTenantHistory,
  setProductSwitch,
  setTenantEnabled,
  slugify,
  startSupport,
  tenantOpensForClient,
  updateTenantStatus,
  validateNewTenant,
  type NewTenantInput,
  type RegistryProduct,
  type RegistryTenant,
  type RegistryTenantStatus,
} from "@/lib/eva/product-registry";

type PendingAction = {
  title: string;
  description: string;
  confirmLabel: string;
  minReason: number;
  run: (reason: string) => Promise<unknown>;
};

const STATUS_TONE: Record<RegistryTenantStatus, "success" | "warning" | "danger" | "neutral"> = {
  pilot: "warning",
  active: "success",
  suspended: "danger",
  closed: "neutral",
};

function errorMessage(error: unknown) {
  const message = (error as { message?: string } | null)?.message ?? "";
  if (message.includes("access_denied")) return "Você não tem permissão para isso nesta empresa.";
  if (message.includes("client_scope"))
    return "Você só pode ligar a instância a uma empresa da qual também é membro.";
  if (message.includes("closed")) return "Instância encerrada não volta a funcionar.";
  if (message.includes("tenant_unavailable"))
    return "Ligue a instância antes de entrar em suporte.";
  if (message.includes("owner_required"))
    return "Só a Diretoria liga ou desliga o produto inteiro.";
  if (message.includes("duplicate") || message.includes("23505"))
    return "Já existe uma instância ou domínio com esse endereço.";
  return "Não foi possível concluir agora. Tente de novo; se continuar, avise a tecnologia.";
}

export default function ProductInstancesV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const isOwner = runtime.data?.ownerCLevel === true;
  const queryClient = useQueryClient();
  const [pending, setPending] = useState<PendingAction | null>(null);
  const [creating, setCreating] = useState(false);
  const [openTenantId, setOpenTenantId] = useState<string | null>(null);

  const registry = useQuery({
    queryKey: ["eva-product-registry", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () => fetchRegistry(empresaId ?? ""),
    staleTime: 15_000,
    retry: false,
  });
  const products = registry.data?.products ?? [];
  const tenants = registry.data?.tenants ?? [];
  const productByCode = new Map(products.map((product) => [product.code, product]));
  const refresh = () => queryClient.invalidateQueries({ queryKey: ["eva-product-registry"] });

  const ask = (action: PendingAction) => setPending(action);
  const confirm = async (reason: string) => {
    if (!pending) return;
    try {
      await pending.run(reason);
      toast.success("Feito", { description: "A mudança ficou registrada no histórico." });
      setPending(null);
      await refresh();
    } catch (error) {
      toast.error("Não deu certo", { description: errorMessage(error) });
    }
  };

  const active = tenants.filter((tenant) =>
    tenantOpensForClient(tenant, productByCode.get(tenant.productCode)),
  ).length;

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Produtos"
        title="Clientes e instâncias"
        description="Qual cliente usa qual produto, em qual instância, e o que está ligado para cada um."
        meta={[
          { label: "Instâncias", value: String(tenants.length), tone: "neutral" },
          {
            label: "Abrindo para o cliente",
            value: String(active),
            tone: active ? "success" : "warning",
          },
        ]}
        actions={
          <Button onClick={() => setCreating(true)} disabled={!empresaId || !products.length}>
            <Plus className="mr-2 size-4" />
            Nova instância
          </Button>
        }
      />
      <SurfaceHint
        icon={Info}
        title="Como funciona"
        description="Tudo nasce desligado. Para o cliente abrir, o produto precisa estar ligado (Diretoria) e a instância também (gestor do produto). Cada mudança pede um motivo e fica no histórico. Esta tela não cobra nem envia mensagens."
      />

      <section>
        <h2 className="mb-3 text-sm font-semibold text-muted-foreground">Produtos</h2>
        <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
          {products.map((product) => (
            <ProductSwitchCard
              key={product.id}
              product={product}
              canSwitch={isOwner}
              onToggle={() =>
                ask({
                  title: `${product.registryEnabled ? "Desligar" : "Ligar"} ${product.name}`,
                  description: product.registryEnabled
                    ? "Nenhuma instância deste produto vai abrir até ligar de novo."
                    : "As instâncias ligadas deste produto passam a abrir para os clientes.",
                  confirmLabel: product.registryEnabled ? "Desligar produto" : "Ligar produto",
                  minReason: 3,
                  run: (reason) => setProductSwitch(product.code, !product.registryEnabled, reason),
                })
              }
            />
          ))}
        </div>
      </section>

      <section className="space-y-3">
        <h2 className="text-sm font-semibold text-muted-foreground">Instâncias desta empresa</h2>
        {registry.isError ? (
          <GlassCard className="p-5 text-sm text-destructive">
            {errorMessage(registry.error)}
          </GlassCard>
        ) : null}
        {!registry.isLoading && !registry.isError && tenants.length === 0 ? (
          <EmptyState
            icon={ServerCog}
            title="Nenhuma instância cadastrada"
            description="Cadastre a primeira em Nova instância. Ela nasce desligada."
          />
        ) : null}
        {tenants.map((tenant) => (
          <TenantCard
            key={tenant.id}
            tenant={tenant}
            product={productByCode.get(tenant.productCode)}
            expanded={openTenantId === tenant.id}
            onExpand={() => setOpenTenantId(openTenantId === tenant.id ? null : tenant.id)}
            onAsk={ask}
            operatorEmpresaId={empresaId ?? ""}
          />
        ))}
      </section>

      <ReasonDialog action={pending} onCancel={() => setPending(null)} onConfirm={confirm} />
      {creating && empresaId ? (
        <NewTenantDialog
          products={products}
          operatorEmpresaId={empresaId}
          onClose={() => setCreating(false)}
          onCreated={async () => {
            setCreating(false);
            toast.success("Instância cadastrada", { description: "Ela nasce desligada." });
            await refresh();
          }}
          onError={(error) => toast.error("Não deu certo", { description: errorMessage(error) })}
        />
      ) : null}
    </div>
  );
}

function ProductSwitchCard({
  product,
  canSwitch,
  onToggle,
}: {
  product: RegistryProduct;
  canSwitch: boolean;
  onToggle: () => void;
}) {
  return (
    <GlassCard className="flex items-center justify-between gap-3 p-4">
      <div className="min-w-0">
        <p className="truncate font-medium">{product.name}</p>
        <p className="text-xs text-muted-foreground">
          {product.code}
          {product.aliases.length ? ` · também ${product.aliases.join(", ")}` : ""}
        </p>
      </div>
      <div className="flex shrink-0 items-center gap-2">
        <StatusBadge tone={product.registryEnabled ? "success" : "neutral"}>
          {product.registryEnabled ? "Ligado" : "Desligado"}
        </StatusBadge>
        {canSwitch ? (
          <Button
            size="sm"
            variant="outline"
            onClick={onToggle}
            aria-label={`${product.registryEnabled ? "Desligar" : "Ligar"} ${product.name}`}
          >
            <Power className="size-4" />
          </Button>
        ) : null}
      </div>
    </GlassCard>
  );
}

function TenantCard({
  tenant,
  product,
  expanded,
  onExpand,
  onAsk,
  operatorEmpresaId,
}: {
  tenant: RegistryTenant;
  product?: RegistryProduct;
  expanded: boolean;
  onExpand: () => void;
  onAsk: (action: PendingAction) => void;
  operatorEmpresaId: string;
}) {
  const opens = tenantOpensForClient(tenant, product);
  const closed = tenant.status === "closed";
  const primaryDomain = tenant.domains.find((domain) => domain.primary) ?? tenant.domains[0];
  return (
    <GlassCard className="p-5">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="truncate text-lg font-semibold">{tenant.displayName}</h3>
          <p className="text-sm text-muted-foreground">
            {tenant.productName} · cliente {tenant.clientEmpresaName}
            {primaryDomain ? ` · ${primaryDomain.hostname}` : ""}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <StatusBadge tone={STATUS_TONE[tenant.status]}>
            {TENANT_STATUS_LABEL[tenant.status]}
          </StatusBadge>
          <StatusBadge tone={opens ? "success" : "neutral"}>
            {opens ? "Abre para o cliente" : "Fechada para o cliente"}
          </StatusBadge>
        </div>
      </div>
      <dl className="mt-4 grid gap-2 text-sm sm:grid-cols-4">
        <Fact label="Instância" value={tenant.enabled ? "Ligada" : "Desligada"} />
        <Fact
          label="Módulos ligados"
          value={String(tenant.modules.filter((module) => module.enabled).length)}
        />
        <Fact
          label="Ficha do cliente"
          value={tenant.clientLeadId ? "Vinculada" : "Não vinculada"}
        />
        <Fact
          label="No produto"
          value={
            tenant.externalRef
              ? `${tenant.externalKind}: ${tenant.externalRef}`
              : "Ainda não ligada"
          }
        />
      </dl>
      <div className="mt-4 flex flex-wrap gap-2">
        <Button
          size="sm"
          variant="outline"
          disabled={closed && !tenant.enabled}
          onClick={() =>
            onAsk({
              title: `${tenant.enabled ? "Desligar" : "Ligar"} ${tenant.displayName}`,
              description: tenant.enabled
                ? "O cliente deixa de abrir esta instância até ligar de novo."
                : "O cliente passa a abrir esta instância se o produto também estiver ligado.",
              confirmLabel: tenant.enabled ? "Desligar instância" : "Ligar instância",
              minReason: 3,
              run: (reason) => setTenantEnabled(tenant.id, !tenant.enabled, reason),
            })
          }
        >
          <Power className="mr-2 size-4" />
          {tenant.enabled ? "Desligar" : "Ligar"}
        </Button>
        {!closed
          ? (["pilot", "active", "suspended", "closed"] as RegistryTenantStatus[])
              .filter((status) => status !== tenant.status)
              .map((status) => (
                <Button
                  key={status}
                  size="sm"
                  variant="ghost"
                  onClick={() =>
                    onAsk({
                      title: `Mudar para ${TENANT_STATUS_LABEL[status]}`,
                      description:
                        status === "closed"
                          ? "Encerrada é definitivo: a instância não volta."
                          : "O status muda na hora e fica no histórico.",
                      confirmLabel: TENANT_STATUS_LABEL[status],
                      minReason: 3,
                      run: (reason) =>
                        updateTenantStatus(operatorEmpresaId, tenant.id, status, reason),
                    })
                  }
                >
                  {TENANT_STATUS_LABEL[status]}
                </Button>
              ))
          : null}
        <Button size="sm" variant="ghost" onClick={onExpand} aria-expanded={expanded}>
          <History className="mr-2 size-4" />
          {expanded ? "Fechar histórico e suporte" : "Histórico e suporte"}
        </Button>
      </div>
      {expanded ? <TenantDetails tenant={tenant} onAsk={onAsk} /> : null}
    </GlassCard>
  );
}

function TenantDetails({
  tenant,
  onAsk,
}: {
  tenant: RegistryTenant;
  onAsk: (action: PendingAction) => void;
}) {
  const history = useQuery({
    queryKey: ["eva-product-registry", "history", tenant.id, tenant.version],
    queryFn: () => fetchTenantHistory(tenant.id),
    retry: false,
  });
  const sessions = useQuery({
    queryKey: ["eva-product-registry", "support", tenant.id],
    queryFn: () => fetchSupportSessions(tenant.id),
    retry: false,
  });
  return (
    <div className="mt-5 grid gap-4 lg:grid-cols-2">
      <div>
        <h4 className="mb-2 text-sm font-semibold">Histórico</h4>
        {history.isError ? (
          <p className="text-sm text-destructive">{errorMessage(history.error)}</p>
        ) : null}
        <ol className="space-y-2 text-sm">
          {(history.data ?? []).map((event) => (
            <li key={event.id} className="rounded-lg border border-border/60 p-2">
              <p className="font-medium">{event.type}</p>
              <p className="text-muted-foreground">{event.reason}</p>
              <p className="text-xs text-muted-foreground">
                {new Date(event.occurredAt).toLocaleString("pt-BR", {
                  timeZone: "America/Sao_Paulo",
                })}
              </p>
            </li>
          ))}
        </ol>
      </div>
      <div>
        <div className="mb-2 flex items-center justify-between gap-2">
          <h4 className="text-sm font-semibold">Suporte</h4>
          <Button
            size="sm"
            variant="outline"
            disabled={!tenant.enabled || tenant.status === "closed"}
            onClick={() =>
              onAsk({
                title: `Entrar em suporte em ${tenant.displayName}`,
                description:
                  "Só leitura, por 60 minutos. Para alterar dados do cliente, o admin do cliente precisa aprovar no produto. Tudo fica registrado.",
                confirmLabel: "Entrar em suporte",
                minReason: 10,
                run: (reason) => startSupport(tenant.id, "read", reason, 60),
              })
            }
          >
            <LifeBuoy className="mr-2 size-4" />
            Entrar em suporte
          </Button>
        </div>
        {sessions.isError ? (
          <p className="text-sm text-destructive">{errorMessage(sessions.error)}</p>
        ) : null}
        <ul className="space-y-2 text-sm">
          {(sessions.data ?? []).map((session) => (
            <li key={session.id} className="rounded-lg border border-border/60 p-2">
              <div className="flex items-center justify-between gap-2">
                <p className="font-medium">
                  {session.scope === "read" ? "Leitura" : "Alteração"} ·{" "}
                  {SUPPORT_STATUS_LABEL[session.status]}
                </p>
                {session.status === "active" || session.status === "requested" ? (
                  <Button
                    size="sm"
                    variant="ghost"
                    onClick={() =>
                      onAsk({
                        title: "Encerrar suporte",
                        description: "A sessão para na hora.",
                        confirmLabel: "Encerrar",
                        minReason: 3,
                        run: (reason) => endSupport(session.id, reason),
                      })
                    }
                  >
                    Encerrar
                  </Button>
                ) : null}
              </div>
              <p className="text-muted-foreground">{session.reason}</p>
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

function ReasonDialog({
  action,
  onCancel,
  onConfirm,
}: {
  action: PendingAction | null;
  onCancel: () => void;
  onConfirm: (reason: string) => Promise<void>;
}) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const ok = reason.trim().length >= (action?.minReason ?? 3);
  return (
    <Dialog
      open={Boolean(action)}
      onOpenChange={(open) => {
        if (!open) {
          setReason("");
          onCancel();
        }
      }}
    >
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{action?.title}</DialogTitle>
          <DialogDescription>{action?.description}</DialogDescription>
        </DialogHeader>
        <div className="space-y-2">
          <Label htmlFor="registry-reason">Motivo</Label>
          <Textarea
            id="registry-reason"
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Por que esta mudança? Fica no histórico."
          />
          {action && action.minReason > 3 ? (
            <p className="text-xs text-muted-foreground">
              Mínimo de {action.minReason} caracteres.
            </p>
          ) : null}
        </div>
        <DialogFooter>
          <Button variant="ghost" onClick={onCancel}>
            Cancelar
          </Button>
          <Button
            disabled={!ok || busy}
            onClick={async () => {
              setBusy(true);
              try {
                await onConfirm(reason.trim());
                setReason("");
              } finally {
                setBusy(false);
              }
            }}
          >
            {action?.confirmLabel ?? "Confirmar"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function NewTenantDialog({
  products,
  operatorEmpresaId,
  onClose,
  onCreated,
  onError,
}: {
  products: RegistryProduct[];
  operatorEmpresaId: string;
  onClose: () => void;
  onCreated: () => Promise<void>;
  onError: (error: unknown) => void;
}) {
  const availableEmpresas = useAvailableEmpresas();
  const [input, setInput] = useState<NewTenantInput>({
    productCode: products[0]?.code ?? "",
    clientEmpresaId: operatorEmpresaId,
    slug: "",
    displayName: "",
  });
  const [reason, setReason] = useState("");
  const [errors, setErrors] = useState<string[]>([]);
  const create = useMutation({
    mutationFn: () => {
      const payload: NewTenantInput = {
        ...input,
        externalKind: input.externalKind?.trim() || undefined,
        externalRef: input.externalRef?.trim() || undefined,
      };
      return createTenant(operatorEmpresaId, payload, reason.trim());
    },
    onSuccess: onCreated,
    onError,
  });
  const set = (patch: Partial<NewTenantInput>) => setInput((current) => ({ ...current, ...patch }));

  return (
    <Dialog open onOpenChange={(open) => (!open ? onClose() : undefined)}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Nova instância</DialogTitle>
          <DialogDescription>Ela nasce desligada. Ligar é um passo separado.</DialogDescription>
        </DialogHeader>
        <form
          className="space-y-3"
          onSubmit={(event) => {
            event.preventDefault();
            const found = validateNewTenant(input, reason);
            setErrors(found);
            if (!found.length) create.mutate();
          }}
        >
          <Field label="Produto" htmlFor="tenant-product">
            <select
              id="tenant-product"
              className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
              value={input.productCode}
              onChange={(event) => set({ productCode: event.target.value })}
            >
              {products.map((product) => (
                <option key={product.code} value={product.code}>
                  {product.name}
                </option>
              ))}
            </select>
          </Field>
          <Field label="Empresa cliente (quem usa)" htmlFor="tenant-client">
            <select
              id="tenant-client"
              className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
              value={input.clientEmpresaId}
              onChange={(event) => set({ clientEmpresaId: event.target.value })}
            >
              {availableEmpresas.empresas.map((empresa) => (
                <option key={empresa.id} value={empresa.id}>
                  {empresa.name}
                </option>
              ))}
            </select>
          </Field>
          <Field label="Nome da instância" htmlFor="tenant-name">
            <Input
              id="tenant-name"
              value={input.displayName}
              onChange={(event) =>
                set({ displayName: event.target.value, slug: slugify(event.target.value) })
              }
            />
          </Field>
          <Field label="Endereço curto" htmlFor="tenant-slug">
            <Input
              id="tenant-slug"
              value={input.slug}
              onChange={(event) => set({ slug: slugify(event.target.value) })}
            />
          </Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="Tipo no produto (opcional)" htmlFor="tenant-kind">
              <Input
                id="tenant-kind"
                placeholder="gestor_organization"
                value={input.externalKind ?? ""}
                onChange={(event) => set({ externalKind: event.target.value })}
              />
            </Field>
            <Field label="Código no produto (opcional)" htmlFor="tenant-ref">
              <Input
                id="tenant-ref"
                value={input.externalRef ?? ""}
                onChange={(event) => set({ externalRef: event.target.value })}
              />
            </Field>
          </div>
          <Field label="Motivo" htmlFor="tenant-reason">
            <Textarea
              id="tenant-reason"
              value={reason}
              onChange={(event) => setReason(event.target.value)}
            />
          </Field>
          {errors.length ? (
            <ul className="space-y-1 text-sm text-destructive" role="alert">
              {errors.map((error) => (
                <li key={error}>{error}</li>
              ))}
            </ul>
          ) : null}
          <DialogFooter>
            <Button type="button" variant="ghost" onClick={onClose}>
              Cancelar
            </Button>
            <Button type="submit" disabled={create.isPending}>
              Cadastrar
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function Field({
  label,
  htmlFor,
  children,
}: {
  label: string;
  htmlFor: string;
  children: React.ReactNode;
}) {
  return (
    <div className="space-y-1.5">
      <Label htmlFor={htmlFor}>{label}</Label>
      {children}
    </div>
  );
}

function Fact({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-lg border border-border/60 p-2">
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className="truncate font-medium">{value}</dd>
    </div>
  );
}

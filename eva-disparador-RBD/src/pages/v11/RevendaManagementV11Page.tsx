import { useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import { Plus, RefreshCw, Store, UsersRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { LeadOwnershipPortfolio } from "@/components/eva/LeadOwnershipPortfolio";
import { EMPTY_LEAD_OWNERSHIP_FILTERS } from "@/lib/eva/lead-ownership";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { normalizeTeamManagementSummary } from "@/lib/eva/v11/team-management";
import {
  useCreateRevenda,
  useRevendaManagement,
  useSetRevendaSalesReady,
} from "@/lib/eva/revenda-client";
import { RevendaAddSellerDialog } from "@/components/eva/RevendaAddSellerDialog";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { FranchiseTaxReferencePanel } from "@/components/eva/FranchiseTaxReferencePanel";
import { LsxReferenceReadOnly } from "@/components/eva/LsxReferenceReadOnly";
import { describeError } from "@/lib/eva/conversation-errors";

export default function RevendaManagementV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const availableEmpresas = useAvailableEmpresas();
  const empresaName = availableEmpresas.empresas.find((empresa) => empresa.id === empresaId)?.name;
  const revendas = useRevendaManagement(empresaId);
  const [dialogOpen, setDialogOpen] = useState(false);
  const [name, setName] = useState("");
  const [code, setCode] = useState("");
  const [leaderUserId, setLeaderUserId] = useState("");
  const [reason, setReason] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const team = useEvaV11ReadModel<unknown>({
    name: "eva_team_management_summary",
    args: empresaId ? { p_empresa_id: empresaId } : {},
    enabled: Boolean(empresaId && dialogOpen),
  });
  const create = useCreateRevenda();
  const attempt = useRef<{ payload: string; key: string } | null>(null);
  const originEmpresaId = useRef(empresaId);
  originEmpresaId.current = empresaId;
  useEffect(() => {
    attempt.current = null;
    setDialogOpen(false);
    setName("");
    setCode("");
    setLeaderUserId("");
    setReason("");
    setFormError(null);
  }, [empresaId]);

  const leaders = useMemo(() => {
    const summary = normalizeTeamManagementSummary(team.data);
    const unique = new Map<string, string>();
    for (const person of summary.people) {
      if (person.active && person.userId && person.name) unique.set(person.userId, person.name);
    }
    return [...unique].map(([userId, fullName]) => ({ userId, fullName }));
  }, [team.data]);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setFormError(null);
    const normalizedName = name.trim();
    const normalizedCode = code.trim().toUpperCase();
    const normalizedReason = reason.trim();
    if (!empresaId) return setFormError("Selecione uma empresa autorizada para continuar.");
    if (!normalizedName || !/^[A-Z0-9][A-Z0-9_-]{1,19}$/.test(normalizedCode)) {
      return setFormError(
        "Informe o nome e um código de 2 a 20 caracteres (letras, números, _ ou -).",
      );
    }
    if (!leaderUserId || !leaders.some((leader) => leader.userId === leaderUserId)) {
      return setFormError("Selecione uma pessoa existente e ativa na empresa como líder.");
    }
    if (normalizedReason.length < 8) {
      return setFormError("Descreva o motivo da criação (mínimo de 8 caracteres).");
    }

    const submittingEmpresaId = empresaId;
    const payloadKey = JSON.stringify([
      empresaId,
      normalizedName,
      normalizedCode,
      leaderUserId,
      normalizedReason,
    ]);
    if (attempt.current?.payload !== payloadKey) {
      attempt.current = { payload: payloadKey, key: crypto.randomUUID() };
    }
    try {
      await create.mutateAsync({
        empresaId,
        name: normalizedName,
        code: normalizedCode,
        leaderUserId,
        reason: normalizedReason,
        idempotencyKey: attempt.current.key,
      });
      if (originEmpresaId.current !== submittingEmpresaId) return;
      attempt.current = null;
      setDialogOpen(false);
      setName("");
      setCode("");
      setLeaderUserId("");
      setReason("");
    } catch (error) {
      if (originEmpresaId.current !== submittingEmpresaId) return;
      setFormError(describeError(error, "Não foi possível criar esta revenda."));
    }
  }

  if (runtime.isLoading || revendas.isLoading) return <V11ReadModelLoading />;
  if (runtime.isError || revendas.isError) {
    return (
      <V11ReadModelError
        message={
          (revendas.error ?? runtime.error) instanceof Error
            ? (revendas.error ?? runtime.error)?.message
            : undefined
        }
        onRetry={() => {
          void runtime.refetch();
          void revendas.refetch();
        }}
      />
    );
  }

  const rows = revendas.data?.revendas ?? [];
  const activeCount = rows.filter((row) => row.active).length;
  const sellerCount = rows.reduce((sum, row) => sum + row.sellerCount, 0);
  const customerCount = rows.reduce((sum, row) => sum + row.customerCount, 0);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Produtos e unidades"
        title="Revendas"
        description="Estrutura comercial por revenda, com liderança, equipe e carteira no escopo da empresa selecionada."
        meta={[{ label: "Empresa", value: empresaName ?? "—", tone: "info" }]}
        actions={
          <>
            <Button
              variant="outline"
              size="icon"
              className="size-10"
              onClick={() => void revendas.refetch()}
              disabled={revendas.isFetching}
              aria-label="Atualizar revendas"
              title="Atualizar revendas"
            >
              <RefreshCw className={revendas.isFetching ? "size-4 animate-spin" : "size-4"} />
            </Button>
            <Dialog open={dialogOpen} onOpenChange={setDialogOpen}>
              <DialogTrigger asChild>
                <Button onClick={() => setFormError(null)}>
                  <Plus className="size-4" />
                  Nova revenda
                </Button>
              </DialogTrigger>
              <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-xl">
                <DialogHeader>
                  <DialogTitle>Criar revenda</DialogTitle>
                  <DialogDescription>
                    A criação é registrada no contexto da empresa e exige uma liderança já
                    existente.
                  </DialogDescription>
                </DialogHeader>
                <form onSubmit={submit} className="space-y-4">
                  <div className="grid gap-4 sm:grid-cols-2">
                    <div className="space-y-2 sm:col-span-2">
                      <Label htmlFor="revenda-name">Nome</Label>
                      <Input
                        id="revenda-name"
                        value={name}
                        onChange={(event) => setName(event.target.value)}
                        maxLength={120}
                        autoComplete="organization"
                        required
                      />
                    </div>
                    <div className="space-y-2">
                      <Label htmlFor="revenda-code">Código</Label>
                      <Input
                        id="revenda-code"
                        value={code}
                        onChange={(event) => setCode(event.target.value.toUpperCase())}
                        maxLength={20}
                        autoCapitalize="characters"
                        required
                      />
                    </div>
                    <div className="space-y-2">
                      <Label>Liderança existente</Label>
                      <Select
                        value={leaderUserId}
                        onValueChange={setLeaderUserId}
                        disabled={team.isLoading || team.isError || !leaders.length}
                      >
                        <SelectTrigger aria-label="Selecionar líder da revenda">
                          <SelectValue
                            placeholder={
                              team.isLoading ? "Carregando pessoas…" : "Selecionar pessoa"
                            }
                          />
                        </SelectTrigger>
                        <SelectContent>
                          {leaders.map((leader) => (
                            <SelectItem key={leader.userId} value={leader.userId}>
                              {leader.fullName}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                      <p className="text-xs leading-5 text-muted-foreground">
                        A lista contém pessoas ativas já vinculadas à empresa; o comando valida o
                        perfil, a função e o contato verificado antes de criar.
                      </p>
                    </div>
                    <div className="space-y-2 sm:col-span-2">
                      <Label htmlFor="revenda-reason">Motivo da criação</Label>
                      <textarea
                        id="revenda-reason"
                        value={reason}
                        onChange={(event) => setReason(event.target.value)}
                        rows={3}
                        maxLength={500}
                        required
                        className="flex min-h-20 w-full rounded-md border border-input bg-transparent px-3 py-2 text-sm shadow-sm outline-none placeholder:text-muted-foreground focus-visible:ring-1 focus-visible:ring-ring"
                      />
                    </div>
                  </div>
                  {team.isError ? (
                    <p role="alert" className="text-sm text-destructive">
                      Não foi possível consultar lideranças desta empresa. Tente novamente antes de
                      criar.
                    </p>
                  ) : !team.isLoading && !leaders.length ? (
                    <p className="rounded-xl border border-border/70 bg-muted/40 p-3 text-sm text-muted-foreground">
                      Não há pessoas ativas vinculadas a esta empresa para atribuir a liderança.
                      Convide ou vincule uma pessoa antes de criar a revenda.
                    </p>
                  ) : null}
                  {formError ? (
                    <p role="alert" className="text-sm text-destructive">
                      {formError}
                    </p>
                  ) : null}
                  <DialogFooter>
                    <Button
                      type="submit"
                      disabled={
                        create.isPending || team.isLoading || team.isError || leaders.length === 0
                      }
                    >
                      {create.isPending ? "Criando…" : "Criar revenda"}
                    </Button>
                  </DialogFooter>
                </form>
              </DialogContent>
            </Dialog>
          </>
        }
      />

      <section className="grid gap-4 md:grid-cols-3" aria-label="Indicadores das revendas">
        <MetricCard
          label="Revendas ativas"
          value={activeCount}
          helper="Unidades ativas na empresa selecionada"
          icon={Store}
          tone="info"
        />
        <MetricCard
          label="Vendedores vinculados"
          value={sellerCount}
          helper="Vendedores vinculados às revendas"
          icon={UsersRound}
          tone="neutral"
        />
        <MetricCard
          label="Clientes na carteira"
          value={customerCount}
          helper="Clientes atendidos pelas revendas"
          icon={UsersRound}
          tone="success"
        />
      </section>

      <FranchiseTaxReferencePanel empresaId={empresaId} />
      <LsxReferenceReadOnly empresaId={empresaId} />

      {rows.length ? (
        <GlassCard className="overflow-hidden p-0">
          <div className="flex flex-wrap items-center justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
            <div>
              <h2 className="font-semibold">Unidades de revenda</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                Abra uma revenda para acompanhar sua equipe, carteira e financeiro.
              </p>
            </div>
            <StatusBadge tone="info">
              {rows.length === 1 ? "1 cadastrada" : `${rows.length} cadastradas`}
            </StatusBadge>
          </div>
          <div className="divide-y divide-border/70">
            {rows.map((row) => (
              <article
                key={row.id}
                className="grid gap-4 px-5 py-5 sm:grid-cols-[minmax(0,1.4fr)_minmax(0,0.8fr)_minmax(0,0.7fr)_auto] sm:items-center sm:px-6"
              >
                <div className="min-w-0">
                  <div className="flex flex-wrap items-center gap-2">
                    <h3 className="truncate font-semibold">{row.name}</h3>
                    <StatusBadge tone={row.active ? "success" : "neutral"}>
                      {row.active ? "Ativa" : "Inativa"}
                    </StatusBadge>
                  </div>
                </div>
                <div className="text-sm">
                  <p className="text-xs uppercase tracking-wide text-muted-foreground">Liderança</p>
                  <p className="mt-1 font-medium">{row.leaderName || "Não atribuída"}</p>
                </div>
                <div className="flex gap-4 text-sm">
                  <span>{row.sellerCount} vendedores</span>
                  <span>{row.customerCount} clientes</span>
                </div>
                {row.commercialModel === REVENDA_COMMERCIAL_MODEL ? (
                  <div className="flex flex-col items-start gap-2 sm:items-end">
                    <SalesReadyToggle
                      empresaId={empresaId}
                      businessUnitId={row.id}
                      salesReady={row.salesReady}
                    />
                    <RevendaAddSellerDialog
                      empresaId={empresaId}
                      businessUnitId={row.id}
                      revendaName={row.name}
                      actor="owner"
                    />
                  </div>
                ) : (
                  <p role="status" className="max-w-56 text-xs leading-5 text-warning">
                    Unidade antiga, ainda fora das regras de revenda. Rode o script de configuração
                    revisado antes de liberar as vendas.
                  </p>
                )}
              </article>
            ))}
          </div>
        </GlassCard>
      ) : (
        <V11ReadModelEmpty description="Ainda não há revendas cadastradas para esta empresa. Use Nova revenda para iniciar uma unidade com uma liderança existente." />
      )}

      <LeadOwnershipPortfolio
        empresaId={empresaId}
        title="Contatos e clientes das revendas"
        description="Dono, canal de origem, comissão, centro de custo e status de cada lead. Troque o dono para ver Eva, vendedores ou franquias."
        initialFilters={{ ...EMPTY_LEAD_OWNERSHIP_FILTERS, ownerKind: "REVENDA" }}
        canTransferOwner
      />
    </div>
  );
}

const REVENDA_COMMERCIAL_MODEL = "mobimedical_revenda_20261004";

function SalesReadyToggle({
  empresaId,
  businessUnitId,
  salesReady,
}: {
  empresaId?: string | null;
  businessUnitId: string;
  salesReady: boolean;
}) {
  const setSalesReady = useSetRevendaSalesReady();
  const key = useRef<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  async function toggle() {
    if (!empresaId) return;
    setError(null);
    key.current ??= crypto.randomUUID();
    try {
      await setSalesReady.mutateAsync({
        empresaId,
        businessUnitId,
        salesReady: !salesReady,
        reason: salesReady
          ? "Gestão suspendeu as vendas da revenda"
          : "Gestão liberou a revenda para vender",
        idempotencyKey: key.current,
      });
      key.current = null;
    } catch (cause) {
      setError(describeError(cause, "Não foi possível alterar a liberação."));
    }
  }
  return (
    <div className="flex flex-col items-start gap-1 sm:items-end">
      <Button
        variant={salesReady ? "outline" : "default"}
        disabled={setSalesReady.isPending}
        onClick={() => void toggle()}
      >
        {salesReady ? "Suspender vendas" : "Liberar para vender"}
      </Button>
      {error ? (
        <p role="alert" className="text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

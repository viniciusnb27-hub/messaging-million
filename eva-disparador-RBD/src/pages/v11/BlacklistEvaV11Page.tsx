import { useCallback, useEffect, useRef, useState } from "react";
import { Plus, ShieldBan } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { ResponsiveTable, type ResponsiveColumn } from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import {
  ALL_PRODUCTS,
  ALL_PRODUCTS_LABEL,
  BLACKLIST_EVA_FLAG,
  REASON_MAX,
  addToBlacklist,
  blacklistErrorText,
  fetchBlacklist,
  isMissingRpc,
  isReasonValid,
  isValidBrazilPhone,
  maskPhone,
  productLabel,
  removeFromBlacklist,
  type BlacklistItem,
  type BlacklistOverview,
} from "@/lib/eva/blacklist-eva";

const NO_PRODUCT = "__none__";

/**
 * Blacklist da EVA (quem pediu para sair, LGPD): uma lista só para a plataforma, por produto.
 * Só a Diretoria vê. Incluir à mão pede motivo; remover pede confirmação e motivo e fica no
 * registro. Pedido do próprio contato não sai daqui. O bloqueio de envio não muda.
 */
export default function BlacklistEvaV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const empresaId = context?.empresaId ?? null;
  const allowed = context?.ownerCLevel === true && Boolean(empresaId);
  const enabled = hasEvaV11Flag(context, BLACKLIST_EVA_FLAG);

  const [product, setProduct] = useState<string>(ALL_PRODUCTS);
  const [search, setSearch] = useState("");
  const [overview, setOverview] = useState<BlacklistOverview | null>(null);
  const [loading, setLoading] = useState(true);
  const [preparing, setPreparing] = useState(false);
  const [failed, setFailed] = useState(false);
  const [addOpen, setAddOpen] = useState(false);
  const [removing, setRemoving] = useState<BlacklistItem | null>(null);

  // Resposta de uma busca antiga não pode sobrescrever a mais nova.
  const requestSeq = useRef(0);

  const load = useCallback(async () => {
    if (!empresaId) return;
    const seq = ++requestSeq.current;
    setLoading(true);
    setFailed(false);
    try {
      const result = await fetchBlacklist(
        empresaId,
        product === ALL_PRODUCTS ? null : product,
        search,
      );
      if (seq !== requestSeq.current) return;
      setOverview(result);
      setPreparing(false);
    } catch (e) {
      if (seq !== requestSeq.current) return;
      if (isMissingRpc(e)) setPreparing(true);
      else setFailed(true);
    } finally {
      if (seq === requestSeq.current) setLoading(false);
    }
  }, [empresaId, product, search]);

  useEffect(() => {
    if (!allowed || !enabled) return;
    const timer = setTimeout(() => void load(), 250);
    return () => clearTimeout(timer);
  }, [allowed, enabled, load]);

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!allowed) return <OwnerOnlyNotice title="Acesso restrito à Diretoria" />;
  if (!enabled) {
    return (
      <EmptyState
        icon={ShieldBan}
        title="Blacklist da EVA ainda não liberada"
        description="Esta lista será aberta quando a Diretoria liberar. O bloqueio de envio já funciona normalmente."
      />
    );
  }

  const products = overview?.products ?? [];
  const columns: ResponsiveColumn<BlacklistItem>[] = [
    {
      key: "numero",
      header: "Número",
      primary: true,
      cell: (item) => <span className="font-mono">{maskPhone(item.phone)}</span>,
    },
    {
      key: "produto",
      header: "Produto",
      cell: (item) => (
        <StatusBadge tone={item.productCode ? "info" : "neutral"}>
          {productLabel(item.productCode, products)}
        </StatusBadge>
      ),
    },
    {
      key: "motivo",
      header: "Motivo",
      cell: (item) => (
        <>
          {item.reason}
          {item.createdByName ? (
            <span className="block text-xs text-muted-foreground">
              Incluído por {item.createdByName}
            </span>
          ) : null}
        </>
      ),
    },
    {
      key: "data",
      header: "Data",
      cell: (item) => (
        <span className="text-muted-foreground">
          {item.createdAt ? new Date(item.createdAt).toLocaleDateString("pt-BR") : "—"}
        </span>
      ),
    },
    {
      key: "acao",
      header: "Ação",
      className: "text-right",
      cell: (item) =>
        item.removable ? (
          <Button variant="outline" size="sm" onClick={() => setRemoving(item)}>
            Liberar
          </Button>
        ) : (
          <span className="text-xs text-muted-foreground">Pedido do contato</span>
        ),
    },
  ];
  const items = overview?.items ?? [];

  return (
    <div className="space-y-6 pb-8" data-testid="blacklist-eva">
      <PageHeader
        eyebrow="Sistema EVA"
        title="Blacklist da EVA (quem pediu para sair)"
        description="Números que nunca recebem mensagem da EVA, por produto. Pedido do próprio contato não pode ser liberado por aqui."
        actions={
          <Button onClick={() => setAddOpen(true)} disabled={preparing}>
            <Plus className="mr-2 h-4 w-4" /> Incluir número
          </Button>
        }
      />

      <GlassCard className="flex flex-col gap-3 p-4 sm:flex-row sm:items-end">
        <div className="space-y-1">
          <Label htmlFor="bl-product">Produto</Label>
          <Select value={product} onValueChange={setProduct}>
            <SelectTrigger id="bl-product" className="w-full sm:w-64">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value={ALL_PRODUCTS}>{ALL_PRODUCTS_LABEL}</SelectItem>
              {products.map((p) => (
                <SelectItem key={p.code} value={p.code}>
                  {p.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div className="min-w-0 flex-1 space-y-1">
          <Label htmlFor="bl-search">Buscar número</Label>
          <Input
            id="bl-search"
            inputMode="numeric"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Só dígitos, ex.: 11999"
          />
        </div>
      </GlassCard>

      {loading && !overview ? (
        <V11ReadModelLoading />
      ) : preparing ? (
        <EmptyState
          icon={ShieldBan}
          title="Lista em preparação"
          description="A base da Blacklist por produto ainda está sendo publicada. Nada foi perdido: o bloqueio de envio continua valendo."
        />
      ) : failed ? (
        <EmptyState
          icon={ShieldBan}
          title="Não foi possível carregar a lista"
          description="Tente de novo em instantes."
          action={<Button onClick={() => void load()}>Tentar de novo</Button>}
        />
      ) : items.length === 0 ? (
        <EmptyState
          icon={ShieldBan}
          title="Nenhum número na lista"
          description="Quem pedir para sair aparece aqui, com o motivo e a data."
        />
      ) : (
        <div className="min-w-0">
          <ResponsiveTable
            caption="Números na lista de bloqueio"
            columns={columns}
            rows={items}
            getRowKey={(item) => item.id}
          />
        </div>
      )}

      {empresaId ? (
        <AddDialog
          open={addOpen}
          onOpenChange={setAddOpen}
          empresaId={empresaId}
          products={products}
          onDone={() => void load()}
        />
      ) : null}
      {empresaId ? (
        <RemoveDialog
          item={removing}
          empresaId={empresaId}
          onClose={() => setRemoving(null)}
          onDone={() => void load()}
        />
      ) : null}
    </div>
  );
}

function AddDialog({
  open,
  onOpenChange,
  empresaId,
  products,
  onDone,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
  products: BlacklistOverview["products"];
  onDone: () => void;
}) {
  const [phone, setPhone] = useState("");
  const [productCode, setProductCode] = useState(NO_PRODUCT);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const valid = isValidBrazilPhone(phone) && isReasonValid(reason);

  const submit = async () => {
    setBusy(true);
    try {
      await addToBlacklist({
        empresaId,
        phone,
        product: productCode === NO_PRODUCT ? null : productCode,
        reason,
      });
      toast.success("Número incluído na Blacklist da EVA");
      setPhone("");
      setReason("");
      onOpenChange(false);
      onDone();
    } catch (e) {
      toast.error(blacklistErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Incluir número na Blacklist da EVA</DialogTitle>
          <DialogDescription>
            O número deixa de receber mensagens do produto escolhido. A inclusão fica registrada.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="bl-phone">Número com DDD</Label>
            <Input
              id="bl-phone"
              inputMode="numeric"
              placeholder="5511999999999"
              value={phone}
              onChange={(e) => setPhone(e.target.value)}
            />
          </div>
          <div className="space-y-2">
            <Label htmlFor="bl-add-product">Produto</Label>
            <Select value={productCode} onValueChange={setProductCode}>
              <SelectTrigger id="bl-add-product">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={NO_PRODUCT}>{ALL_PRODUCTS_LABEL}</SelectItem>
                {products.map((p) => (
                  <SelectItem key={p.code} value={p.code}>
                    {p.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-2">
            <Label htmlFor="bl-reason">Motivo</Label>
            <Textarea
              id="bl-reason"
              rows={2}
              maxLength={REASON_MAX}
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              placeholder="Ex.: pediu para sair pelo telefone"
            />
          </div>
          <Button className="w-full" disabled={!valid || busy} onClick={() => void submit()}>
            {busy ? "Salvando…" : "Incluir"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}

function RemoveDialog({
  item,
  empresaId,
  onClose,
  onDone,
}: {
  item: BlacklistItem | null;
  empresaId: string;
  onClose: () => void;
  onDone: () => void;
}) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);

  const submit = async () => {
    if (!item) return;
    setBusy(true);
    try {
      await removeFromBlacklist(empresaId, item.id, reason);
      toast.success("Número liberado. O registro ficou guardado.");
      setReason("");
      onClose();
      onDone();
    } catch (e) {
      toast.error(blacklistErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <AlertDialog open={Boolean(item)} onOpenChange={(open) => (open ? null : onClose())}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Liberar este número?</AlertDialogTitle>
          <AlertDialogDescription>
            {item ? maskPhone(item.phone) : ""} voltará a poder receber mensagens. Quem libera e o
            motivo ficam no registro (LGPD).
          </AlertDialogDescription>
        </AlertDialogHeader>
        <div className="space-y-2">
          <Label htmlFor="bl-remove-reason">Motivo da liberação</Label>
          <Textarea
            id="bl-remove-reason"
            rows={2}
            maxLength={REASON_MAX}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
          />
        </div>
        <AlertDialogFooter>
          <AlertDialogCancel disabled={busy}>Voltar</AlertDialogCancel>
          <Button disabled={busy || !isReasonValid(reason)} onClick={() => void submit()}>
            {busy ? "Aguarde…" : "Sim, liberar"}
          </Button>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

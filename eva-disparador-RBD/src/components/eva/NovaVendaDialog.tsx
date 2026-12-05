import { useId, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useNavigate } from "react-router-dom";
import { Plus } from "lucide-react";
import { toast } from "sonner";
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
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useUserRole } from "@/hooks/useUserRole";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { FAMILY_MIN_LIVES, familyMaxLives, stepLives } from "@/lib/eva/lives-counter";
import { PERSON_PLAN_OPTIONS, formatCents, sellerSaleHref } from "@/lib/eva/seller-sale";
import { quoteSellerProposal, type ProposalCustomerKind } from "@/lib/eva/seller-proposal-client";
import {
  EMPTY_NOVA_VENDA_FORM,
  FLAG_VENDEDOR_NOVA_VENDA,
  MENSAGEM_BLOQUEADO,
  MENSAGEM_JA_EXISTE,
  NOVA_VENDA_NOTE_MAX,
  criarNovaVenda,
  pedidoAoSupervisorTexto,
  quoteArgsFor,
  savePrefill,
  validateNovaVenda,
  type NovaVendaErrors,
  type NovaVendaForm,
  type NovaVendaResultado,
} from "@/lib/eva/vendedor-nova-venda";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";

/** Vendedor e supervisor, com a flag `eva.vendedor_nova_venda` ligada na empresa. */
export function useNovaVendaDisponivel() {
  const runtime = useEvaV11Runtime();
  const { roles } = useUserRole();
  const papel = (roles ?? []).some((role) => role === "seller" || role === "supervisor");
  return papel && hasEvaV11Flag(runtime.data, FLAG_VENDEDOR_NOVA_VENDA);
}

/** Botão "Nova venda": some sozinho quando a flag está desligada ou o papel não vende. */
export function NovaVendaButton({ variant = "default" }: { variant?: "default" | "outline" }) {
  const disponivel = useNovaVendaDisponivel();
  const userId = useAuthStore((state) => state.user?.id);
  const [open, setOpen] = useState(false);
  const empresaId = getSelectedEmpresaId(userId);
  if (!disponivel || !empresaId) return null;
  return (
    <>
      <Button variant={variant} onClick={() => setOpen(true)}>
        <Plus className="mr-2 h-4 w-4" aria-hidden="true" />
        Nova venda
      </Button>
      <NovaVendaDialog open={open} onOpenChange={setOpen} empresaId={empresaId} />
    </>
  );
}

const KINDS: ReadonlyArray<readonly [ProposalCustomerKind, string]> = [
  ["PERSON", "Pessoa física / MEI"],
  ["COMPANY", "Empresa"],
];

export function NovaVendaDialog({
  open,
  onOpenChange,
  empresaId,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
}) {
  const id = useId();
  const navigate = useNavigate();
  const [form, setForm] = useState<NovaVendaForm>(EMPTY_NOVA_VENDA_FORM);
  const [errors, setErrors] = useState<NovaVendaErrors>({});
  const [busy, setBusy] = useState(false);
  const [failure, setFailure] = useState("");
  const [blocked, setBlocked] = useState<NovaVendaResultado | null>(null);

  const quoteArgs = quoteArgsFor(form);
  const quote = useQuery({
    queryKey: ["nova-venda-cotacao", empresaId, quoteArgs.kind, quoteArgs.plan, quoteArgs.lives],
    enabled: open,
    staleTime: 60_000,
    retry: false,
    queryFn: () => quoteSellerProposal(empresaId, quoteArgs.kind, quoteArgs.plan, quoteArgs.lives),
  });
  // Máximo de vidas do Familiar: vem da regra do servidor (a mesma chave da cotação base).
  const familyRule = useQuery({
    queryKey: ["nova-venda-cotacao", empresaId, "PERSON", "FAMILY", null],
    enabled: open && form.kind === "PERSON" && form.plan === "FAMILY",
    staleTime: 60_000,
    retry: false,
    queryFn: () => quoteSellerProposal(empresaId, "PERSON", "FAMILY", null),
  });
  const familyMax = familyMaxLives(familyRule.data?.extraPersonMaxLives);

  const patch = (next: Partial<NovaVendaForm>) => {
    setForm((current) => ({ ...current, ...next }));
    setBlocked(null);
    setFailure("");
  };

  const close = (next: boolean) => {
    if (!next) {
      setForm(EMPTY_NOVA_VENDA_FORM);
      setErrors({});
      setBlocked(null);
      setFailure("");
    }
    onOpenChange(next);
  };

  const submit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (busy) return;
    const found = validateNovaVenda(form);
    setErrors(found);
    if (Object.keys(found).length > 0) return;
    setBusy(true);
    setFailure("");
    setBlocked(null);
    try {
      const result = await criarNovaVenda(empresaId, form);
      if (result.status === "criado") {
        savePrefill(result.leadId, {
          kind: form.kind,
          plan: form.plan,
          lives: form.lives,
          document: form.document.replace(/[^0-9a-zA-Z]/g, ""),
          name: form.name.trim(),
          semConversa: !result.whatsappValidado,
        });
        toast.success("Venda criada. Monte a proposta na aba Venda.");
        close(false);
        navigate(sellerSaleHref(result.leadId));
      } else if (result.status === "meu") {
        toast.info(`${MENSAGEM_JA_EXISTE}. Abrindo o seu lead.`);
        close(false);
        navigate(sellerSaleHref(result.leadId));
      } else {
        setBlocked(result);
      }
    } catch (error) {
      setFailure(error instanceof Error ? error.message : "Não foi possível criar a venda.");
    } finally {
      setBusy(false);
    }
  };

  const askSupervisor = async () => {
    try {
      await navigator.clipboard.writeText(pedidoAoSupervisorTexto(form.phone));
      toast.success("Pedido copiado. Cole na conversa com o seu supervisor.");
    } catch {
      toast.error("Não foi possível copiar. Avise o seu supervisor pelo canal de sempre.");
    }
  };

  const livesMin = form.kind === "COMPANY" ? 1 : FAMILY_MIN_LIVES;
  const showLives = form.kind === "COMPANY" || form.plan === "FAMILY";

  return (
    <Dialog open={open} onOpenChange={close}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Nova venda</DialogTitle>
          <DialogDescription>
            Cadastre o cliente que você mesmo trouxe. O lead fica com você e você monta a proposta
            em seguida.
          </DialogDescription>
        </DialogHeader>
        <form className="space-y-4" onSubmit={submit} noValidate>
          <div className="space-y-2">
            <Label htmlFor={`${id}-name`}>Nome do cliente</Label>
            <Input
              id={`${id}-name`}
              value={form.name}
              disabled={busy}
              aria-invalid={Boolean(errors.name)}
              onChange={(event) => patch({ name: event.target.value })}
            />
            {errors.name ? (
              <p role="alert" className="text-xs text-destructive">
                {errors.name}
              </p>
            ) : null}
          </div>
          <div className="space-y-2">
            <Label htmlFor={`${id}-phone`}>WhatsApp</Label>
            <Input
              id={`${id}-phone`}
              inputMode="tel"
              placeholder="(41) 99999-0000"
              value={form.phone}
              disabled={busy}
              aria-invalid={Boolean(errors.phone)}
              onChange={(event) => patch({ phone: event.target.value })}
            />
            {errors.phone ? (
              <p role="alert" className="text-xs text-destructive">
                {errors.phone}
              </p>
            ) : null}
          </div>
          <div className="space-y-2">
            <Label htmlFor={`${id}-document`}>CPF ou CNPJ (opcional)</Label>
            <Input
              id={`${id}-document`}
              inputMode="numeric"
              value={form.document}
              disabled={busy}
              aria-invalid={Boolean(errors.document)}
              onChange={(event) => patch({ document: event.target.value })}
            />
            {errors.document ? (
              <p role="alert" className="text-xs text-destructive">
                {errors.document}
              </p>
            ) : null}
          </div>

          <div className="space-y-2">
            <span className="text-sm font-medium">Tipo de cliente</span>
            <div className="flex flex-wrap gap-1" role="radiogroup" aria-label="Tipo de cliente">
              {KINDS.map(([value, label]) => (
                <button
                  key={value}
                  type="button"
                  role="radio"
                  aria-checked={form.kind === value}
                  disabled={busy}
                  onClick={() =>
                    patch({
                      kind: value,
                      lives: value === "COMPANY" ? Math.max(form.lives, 5) : 1,
                      plan: "INDIVIDUAL",
                    })
                  }
                  className={`min-h-11 rounded-md border px-3 py-1 text-sm ${
                    form.kind === value
                      ? "border-primary bg-primary/10 font-medium"
                      : "text-muted-foreground"
                  }`}
                >
                  {label}
                </button>
              ))}
            </div>
          </div>

          {form.kind === "PERSON" ? (
            <div className="space-y-2">
              <span className="text-sm font-medium">Plano</span>
              <div className="grid gap-2 sm:grid-cols-3" role="radiogroup" aria-label="Plano">
                {PERSON_PLAN_OPTIONS.map((item) => (
                  <button
                    key={item.code}
                    type="button"
                    role="radio"
                    aria-checked={form.plan === item.code}
                    disabled={busy}
                    onClick={() =>
                      patch({
                        plan: item.code,
                        lives:
                          item.code === "INDIVIDUAL"
                            ? 1
                            : item.code === "DUAL"
                              ? 2
                              : FAMILY_MIN_LIVES,
                      })
                    }
                    className={`min-h-11 rounded-md border p-2 text-left text-sm ${
                      form.plan === item.code ? "border-primary bg-primary/10" : ""
                    }`}
                  >
                    <span className="block font-medium">{item.label}</span>
                    <span className="block text-xs text-muted-foreground">{item.detail}</span>
                  </button>
                ))}
              </div>
            </div>
          ) : null}

          {showLives ? (
            <div className="flex items-center gap-2" role="group" aria-label="Número de vidas">
              <Button
                type="button"
                size="icon"
                variant="outline"
                aria-label="Tirar uma vida"
                disabled={busy || form.lives <= livesMin}
                onClick={() =>
                  patch({
                    lives: stepLives(
                      form.lives,
                      -1,
                      livesMin,
                      form.kind === "COMPANY" ? 100000 : familyMax,
                    ),
                  })
                }
              >
                −
              </Button>
              <span className="min-w-[5rem] text-center text-sm font-medium" aria-live="polite">
                {form.lives} {form.lives === 1 ? "vida" : "vidas"}
              </span>
              <Button
                type="button"
                size="icon"
                variant="outline"
                aria-label="Somar uma vida"
                disabled={busy || (form.kind !== "COMPANY" && form.lives >= familyMax)}
                onClick={() =>
                  patch({
                    lives: stepLives(
                      form.lives,
                      1,
                      livesMin,
                      form.kind === "COMPANY" ? 100000 : familyMax,
                    ),
                  })
                }
              >
                +
              </Button>
            </div>
          ) : null}

          <div className="rounded-md bg-muted/60 p-3 text-sm" role="status" aria-live="polite">
            {quote.isLoading ? (
              <p>Calculando o valor…</p>
            ) : quote.isError || !quote.data ? (
              <p className="text-muted-foreground">
                O valor aparece na aba Venda, calculado pela EVA.
              </p>
            ) : (
              <p className="text-lg font-semibold">
                {formatCents(quote.data.monthlyAmountCents)}/mês
              </p>
            )}
          </div>

          <div className="space-y-2">
            <Label htmlFor={`${id}-note`}>Observação</Label>
            <Textarea
              id={`${id}-note`}
              rows={2}
              maxLength={NOVA_VENDA_NOTE_MAX}
              value={form.note}
              disabled={busy}
              onChange={(event) => patch({ note: event.target.value })}
            />
          </div>

          {blocked?.status === "outro" ? (
            <div role="alert" className="space-y-2 rounded-md border border-warning p-3 text-sm">
              <p className="font-medium">{MENSAGEM_JA_EXISTE}</p>
              <p>
                Ele já está na EVA e não está na sua carteira, então não dá para criar de novo. Peça
                ao seu supervisor para ver o que fazer.
              </p>
              <Button
                type="button"
                size="sm"
                variant="outline"
                onClick={() => void askSupervisor()}
              >
                Pedir ao supervisor
              </Button>
            </div>
          ) : null}
          {blocked?.status === "bloqueado" ? (
            <p role="alert" className="rounded-md border border-destructive p-3 text-sm">
              {MENSAGEM_BLOQUEADO}
            </p>
          ) : null}
          {blocked?.status === "telefone_invalido" ? (
            <p role="alert" className="text-sm text-destructive">
              WhatsApp inválido. Use DDD e número.
            </p>
          ) : null}
          {blocked?.status === "sem_funil" ? (
            <p role="alert" className="text-sm text-destructive">
              O funil Comercial MobiMedical não está liberado para a sua conta. Fale com a gestão.
            </p>
          ) : null}
          {failure ? (
            <p role="alert" className="text-sm text-destructive">
              {failure}
            </p>
          ) : null}

          <DialogFooter>
            <Button type="button" variant="outline" disabled={busy} onClick={() => close(false)}>
              Cancelar
            </Button>
            <Button type="submit" disabled={busy}>
              {busy ? "Criando…" : "Criar venda"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

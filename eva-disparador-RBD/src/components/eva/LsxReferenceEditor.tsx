import { useRef, useState } from "react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import {
  describeRevendaReferenceError,
  useFranchiseLsxReferences,
  useRegisterFranchiseLsxReference,
} from "@/lib/eva/revenda-client";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";
import { describeError } from "@/lib/eva/conversation-errors";

/**
 * Faixas da referência LSX por vida (custo por vida coberta, usado nos 30% da franquia).
 * Compartilhada: o Financeiro só lê (LsxReferenceReadOnly) e a página do produto MobiMedical
 * edita (LsxReferenceEditor). Um só lugar de edição.
 */
export function LsxReferenceList({
  empresaId,
  emptyMessage,
}: {
  empresaId?: string | null;
  emptyMessage?: React.ReactNode;
}) {
  const references = useFranchiseLsxReferences(empresaId);
  if (references.isLoading) {
    return (
      <p className="text-sm text-muted-foreground" role="status">
        Carregando referência…
      </p>
    );
  }
  if (references.isError) {
    return (
      <p role="alert" className="text-xs text-destructive">
        {describeError(references.error, "Não foi possível consultar a referência LSX.")}
      </p>
    );
  }
  if (!references.data?.length) {
    return (
      <>
        {emptyMessage ?? (
          <p className="text-sm text-warning">
            Nenhuma referência aprovada: a participação das franquias fica bloqueada até alguém
            aprovar.
          </p>
        )}
      </>
    );
  }
  return (
    <ul className="divide-y divide-border/60 text-sm">
      {references.data.map((reference) => (
        <li key={reference.id} className="flex flex-wrap justify-between gap-x-3 gap-y-1 py-2">
          <span>
            {reference.maxLives == null
              ? `A partir de ${reference.minLives} vidas`
              : `De ${reference.minLives} a ${reference.maxLives} vidas`}{" "}
            · desde {formatDateBR(reference.effectiveFrom)}
          </span>
          <span className="font-semibold">{formatMoneyCents(reference.costPerLifeCents)}</span>
        </li>
      ))}
    </ul>
  );
}

/** Editor da referência LSX por vida. Mora em Integrações → LSX (o produto MobiMedical só lê e tem atalho). */
export function LsxReferenceEditor({
  empresaId,
  embedded = false,
}: {
  empresaId?: string | null;
  /** Dentro de outro cartão (Integrações → LSX): sem moldura e sem título próprio. */
  embedded?: boolean;
}) {
  const register = useRegisterFranchiseLsxReference();
  const key = useRef<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function registerPilotReference() {
    if (!empresaId) return;
    setError(null);
    key.current ??= crypto.randomUUID();
    try {
      await register.mutateAsync({
        empresaId,
        version: "lsx-20261015-v1",
        tierCode: "UNDER_500",
        minLives: 0,
        maxLives: 499,
        costPerLifeCents: 690,
        effectiveFrom: new Date().toISOString().slice(0, 8) + "01",
        reason: "Decisão do dono em 2026-10-15: R$ 6,90 por vida abaixo de 500 vidas",
        idempotencyKey: key.current,
      });
      key.current = null;
    } catch (cause) {
      setError(describeRevendaReferenceError(cause, "Não foi possível registrar a referência."));
    }
  }

  const Wrapper = embedded ? EmbeddedWrapper : GlassCard;
  return (
    <Wrapper className="space-y-3 p-5 sm:p-6">
      <div hidden={embedded}>
        <h2 className="font-semibold">Referência LSX por vida</h2>
        <p className="mt-1 text-sm leading-6 text-muted-foreground">
          A participação de 30% só é calculada quando existe uma referência aprovada. O mínimo
          mensal da LSX é custo da MobiMedical e não sai dos 30%.
        </p>
      </div>
      <LsxReferenceList
        empresaId={empresaId}
        emptyMessage={
          <div className="space-y-2">
            <p className="text-sm text-warning">
              Nenhuma referência aprovada: a participação das franquias fica bloqueada até alguém
              aprovar.
            </p>
            <Button disabled={register.isPending} onClick={() => void registerPilotReference()}>
              Registrar R$ 6,90 por vida (abaixo de 500 vidas)
            </Button>
          </div>
        }
      />
      {error ? (
        <p role="alert" className="text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </Wrapper>
  );
}

function EmbeddedWrapper({ children }: { className?: string; children: React.ReactNode }) {
  return <div className="space-y-3">{children}</div>;
}

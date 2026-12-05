import { useRef, useState, type FormEvent } from "react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  useFranchiseTaxReferences,
  useRegisterFranchiseTaxReference,
} from "@/lib/eva/revenda-client";
import { businessDateOnly } from "@/lib/eva/business-date";
import { formatDateBR } from "@/lib/eva/v11/format";
import { describeError } from "@/lib/eva/conversation-errors";
import {
  describeDuplicateTaxReference,
  describeTaxReferenceError,
  findTaxReferenceOnDate,
  formatRateBps,
  pickCurrentTaxReference,
} from "@/lib/eva/franchise-reference-errors";

/** Suggested starting point only; nothing is used until the owner approves it. */
const SUGGESTED_RATE_PERCENT = "15,5";
const SUGGESTED_DETAIL = "Anexo V, faixa 1 (Fator R abaixo de 28%)";

function firstDayOfCurrentMonth() {
  return `${businessDateOnly().slice(0, 7)}-01`;
}

function parseRatePercentToBps(value: string): number | null {
  const normalized = value.trim().replace(",", ".");
  if (!/^\d{1,3}(\.\d{1,2})?$/.test(normalized)) return null;
  const bps = Math.round(Number(normalized) * 100);
  return bps >= 1 && bps <= 10000 ? bps : null;
}

export function FranchiseTaxReferencePanel({ empresaId }: { empresaId?: string | null }) {
  const references = useFranchiseTaxReferences(empresaId);
  const register = useRegisterFranchiseTaxReference();
  const key = useRef<{ payload: string; key: string } | null>(null);
  const [rate, setRate] = useState(SUGGESTED_RATE_PERCENT);
  const [detail, setDetail] = useState(SUGGESTED_DETAIL);
  const [effectiveFrom, setEffectiveFrom] = useState(firstDayOfCurrentMonth);
  const [error, setError] = useState<string | null>(null);
  const [done, setDone] = useState<string | null>(null);
  const today = businessDateOnly();
  const current = pickCurrentTaxReference(references.data, today);
  const others = (references.data ?? []).filter((reference) => reference.id !== current?.id);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!empresaId) return;
    setError(null);
    setDone(null);
    const rateBps = parseRatePercentToBps(rate);
    if (rateBps == null) return setError("Informe a alíquota em %, por exemplo 15,5.");
    if (!/^\d{4}-\d{2}-\d{2}$/.test(effectiveFrom)) return setError("Informe a data de início.");
    const duplicate = findTaxReferenceOnDate(references.data, effectiveFrom);
    if (duplicate) return setError(describeDuplicateTaxReference(duplicate));
    const payload = JSON.stringify([empresaId, rateBps, detail.trim(), effectiveFrom]);
    if (key.current?.payload !== payload) key.current = { payload, key: crypto.randomUUID() };
    try {
      await register.mutateAsync({
        empresaId,
        version: `simples-${effectiveFrom}-${rateBps}`,
        taxRegime: "SIMPLES_NACIONAL",
        regimeDetail: detail.trim() || null,
        rateBps,
        effectiveFrom,
        reason: `Alíquota de referência aprovada pelo dono: ${formatRateBps(rateBps)}`,
        idempotencyKey: key.current.key,
      });
      key.current = null;
      setDone(
        `Alíquota de ${formatRateBps(rateBps)} aprovada a partir de ${formatDateBR(effectiveFrom)}.`,
      );
    } catch (cause) {
      setError(describeTaxReferenceError(cause));
    }
  }

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <div>
        <h2 className="font-semibold">Imposto de referência da empresa emissora</h2>
        <p className="mt-1 text-sm leading-6 text-muted-foreground">
          Alíquota efetiva do Simples Nacional da empresa que emite a nota da Telemedicina. Quando o
          imposto mudar, aprove uma nova alíquota com a data de início: a participação de 30% das
          franquias acompanha a partir dessa data.
        </p>
      </div>
      {current ? (
        <p className="text-sm">
          Em vigor: <strong>{formatRateBps(current.rateBps)}</strong>
          {current.regimeDetail ? ` · ${current.regimeDetail}` : ""} · desde{" "}
          {formatDateBR(current.effectiveFrom)}
        </p>
      ) : (
        <p className="text-sm text-warning">
          Nenhuma alíquota em vigor: a participação das franquias fica bloqueada. O valor abaixo é
          só uma sugestão e só passa a valer depois de você aprovar.
        </p>
      )}
      {others.length ? (
        <details className="text-sm">
          <summary className="cursor-pointer text-muted-foreground">
            Outras alíquotas aprovadas ({others.length})
          </summary>
          <ul className="mt-2 divide-y divide-border/60">
            {others.map((reference) => (
              <li key={reference.id} className="flex flex-wrap justify-between gap-x-3 py-1.5">
                <span>
                  {formatDateBR(reference.effectiveFrom)}
                  {reference.regimeDetail ? ` · ${reference.regimeDetail}` : ""}
                </span>
                <span className="font-semibold">{formatRateBps(reference.rateBps)}</span>
              </li>
            ))}
          </ul>
        </details>
      ) : null}
      <form
        className="grid gap-3 sm:grid-cols-[8rem_minmax(0,1fr)_10rem_auto]"
        onSubmit={submit}
        noValidate
      >
        <div className="space-y-1">
          <Label htmlFor="franchise-tax-rate">Alíquota (%)</Label>
          <Input
            id="franchise-tax-rate"
            inputMode="decimal"
            value={rate}
            onChange={(event) => setRate(event.target.value)}
          />
        </div>
        <div className="space-y-1">
          <Label htmlFor="franchise-tax-detail">Enquadramento</Label>
          <Input
            id="franchise-tax-detail"
            value={detail}
            onChange={(event) => setDetail(event.target.value)}
          />
        </div>
        <div className="space-y-1">
          <Label htmlFor="franchise-tax-from">Vale a partir de</Label>
          <Input
            id="franchise-tax-from"
            type="date"
            value={effectiveFrom}
            onChange={(event) => setEffectiveFrom(event.target.value)}
          />
        </div>
        <Button className="self-end" type="submit" disabled={register.isPending || !empresaId}>
          Aprovar alíquota
        </Button>
      </form>
      {done ? (
        <p role="status" className="text-sm text-success">
          {done}
        </p>
      ) : null}
      {error || references.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {error ?? describeError(references.error, "Não foi possível consultar as alíquotas.")}
        </p>
      ) : null}
    </GlassCard>
  );
}

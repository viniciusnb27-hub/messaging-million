/**
 * Contador de vidas da proposta (só tela). O preço NÃO é calculado aqui: a prévia vem da cotação do
 * servidor (`eva_seller_proposal_quote`) e o servidor recalcula tudo de novo ao salvar.
 */
import { formatCents } from "@/lib/eva/seller-sale";

export const FAMILY_MIN_LIVES = 3;
/** Máximo de reserva quando a regra do produto não informa um (anotado no relatório do trem). */
export const FAMILY_FALLBACK_MAX_LIVES = 10;

export function clampLives(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) return min;
  return Math.min(max, Math.max(min, Math.trunc(value)));
}

/** "+" ou "−": soma ou tira uma vida sem sair de [min, max]. */
export function stepLives(current: number, delta: 1 | -1, min: number, max: number): number {
  return clampLives(current + delta, min, max);
}

/** Valor inicial do contador: as vidas que a IA coletou (se houver), dentro dos limites. */
export function initialLives(captured: number | null | undefined, min: number, max: number) {
  return captured && captured > 0 ? clampLives(captured, min, max) : min;
}

/** Máximo vindo da regra do produto (cotação do servidor); sem regra, o de reserva. */
export function familyMaxLives(ruleMax: number | null | undefined): number {
  return ruleMax && ruleMax >= FAMILY_MIN_LIVES ? ruleMax : FAMILY_FALLBACK_MAX_LIVES;
}

/** Máximo de vidas da Empresa quando a tabela do servidor não informa um (anotado no relatório). */
export const COMPANY_FALLBACK_MAX_LIVES = 50;

/** Máximo vindo da tabela da Empresa (servidor); sem máximo informado, o de reserva. */
export function companyMaxLives(tableMax: number | null | undefined): number {
  return tableMax && tableMax >= 1 ? tableMax : COMPANY_FALLBACK_MAX_LIVES;
}

type CompanyBand = {
  minLives: number;
  maxLives: number | null;
  amountCents: number;
  unitAmountCents: number | null;
  extraLifeAmountCents: number | null;
};

export type CompanyPriceRow = { key: string; label: string; amountCents: number; detail: string };

const livesLabel = (n: number) => `${n} ${n === 1 ? "vida" : "vidas"}`;

/**
 * Linhas da "Tabela de preços" da Empresa a partir da tabela do servidor (nada fixo aqui): uma
 * linha por faixa e, na última, o valor por vida acima dela até o máximo.
 */
export function companyPriceRows(
  bands: readonly CompanyBand[],
  tableMax: number | null | undefined,
): CompanyPriceRow[] {
  return [...bands]
    .sort((a, b) => a.minLives - b.minLives)
    .map((band) => {
      const upTo = band.maxLives ?? tableMax ?? null;
      const limit = upTo ? `, até ${livesLabel(upTo)}` : "";
      let detail = "mensal";
      let label = livesLabel(band.minLives);
      if (band.extraLifeAmountCents && upTo !== band.minLives) {
        detail = `+ ${formatCents(band.extraLifeAmountCents)} por vida acima de ${band.minLives}${limit}`;
      } else if (band.unitAmountCents && upTo !== band.minLives) {
        // Tabela antiga (preço por vida): o valor mostrado é o do mínimo da faixa.
        detail = `${formatCents(band.unitAmountCents)} por vida`;
        label = upTo ? `${band.minLives} a ${upTo} vidas` : `${band.minLives} vidas ou mais`;
      }
      return {
        key: String(band.minLives),
        label,
        amountCents: band.amountCents,
        detail,
      };
    });
}

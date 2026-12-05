import { mentionsCauseOfDeath, CAUSE_OF_DEATH_MESSAGE } from "./funeral-assistance";
import type { AssistanceStepConfig, AssistanceStepTemplate } from "./funeral-assistance";

/**
 * Formulário da configuração da assistência funeral (frente J3): etapas do
 * atendimento e tolerância de atraso. As regras repetem as do banco
 * (command_configure_assistance_steps e command_update_assistance_settings),
 * que confere tudo de novo.
 */

export interface StepRow extends AssistanceStepConfig {
  /** Chave da linha na tela (o código pode ainda não existir). */
  key: string;
  /** Etapa que já existe no banco: o código não muda. */
  existing: boolean;
}

export const MAX_STEPS = 30;

export function rowsFromTemplates(steps: AssistanceStepTemplate[]): StepRow[] {
  return [...steps]
    .sort((left, right) => left.position - right.position)
    .map((step) => ({
      key: step.code,
      code: step.code,
      name: step.name,
      description: step.description ?? "",
      required: step.required,
      existing: true,
    }));
}

/** Código da etapa nova a partir do nome: RECEBER_CHAMADO, sem acento. */
export function stepCodeFromName(name: string, taken: ReadonlySet<string>): string {
  let base = name
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
  if (!/^[A-Z]/.test(base)) base = `ETAPA_${base}`;
  base = base.slice(0, 36).replace(/_+$/g, "");
  if (base.length < 2) base = "ETAPA";
  let code = base;
  for (let suffix = 2; taken.has(code); suffix += 1) code = `${base}_${suffix}`;
  return code;
}

/** Monta a lista para o banco: etapa nova ganha código; ordem = posição. */
export function stepsForSave(rows: StepRow[]): AssistanceStepConfig[] {
  const taken = new Set(rows.filter((row) => row.existing).map((row) => row.code));
  return rows.map((row) => {
    let code = row.code;
    if (!row.existing) {
      code = stepCodeFromName(row.name, taken);
      taken.add(code);
    }
    return {
      code,
      name: row.name.trim(),
      description: row.description.trim(),
      required: row.required,
    };
  });
}

export function validateSteps(rows: StepRow[]): string[] {
  const errors: string[] = [];
  if (rows.length === 0 || rows.length > MAX_STEPS) {
    errors.push(`Informe de 1 a ${MAX_STEPS} etapas.`);
  }
  rows.forEach((row, index) => {
    const position = index + 1;
    const name = row.name.trim();
    if (name.length < 2 || name.length > 120) {
      errors.push(`Etapa ${position}: o nome precisa ter de 2 a 120 letras.`);
    }
    if (row.description.trim().length > 300) {
      errors.push(`Etapa ${position}: a descrição pode ter até 300 letras.`);
    }
    if (mentionsCauseOfDeath(name) || mentionsCauseOfDeath(row.description)) {
      errors.push(`Etapa ${position}: ${CAUSE_OF_DEATH_MESSAGE}`);
    }
  });
  return errors;
}

/** Tolerância em dias: vazio = pendente do cliente (null). */
export function parseTolerance(value: string): { days: number | null; error?: string } {
  const text = value.trim();
  if (!text) return { days: null };
  if (!/^\d{1,3}$/.test(text) || Number(text) > 365) {
    return { days: null, error: "Use um número de 0 a 365 dias, ou deixe vazio (pendente)." };
  }
  return { days: Number(text) };
}

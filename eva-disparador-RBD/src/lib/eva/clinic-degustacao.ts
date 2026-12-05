import { evaRpc, type EvaRpcArgsParam, type EvaRpcName } from "@/integrations/supabase/rpc";

// Degustação MobiMedical (20261026210000): a Diretoria escolhe o modo por produto.
// Decisão do dono de 26/10 (20261026750000): o padrão é "1 consulta" (CONSULTA).
// O banco autoriza só a Diretoria; mudar vale para as próximas concessões e
// nunca altera degustação já concedida ou em andamento.

export type DegustacaoKind = "CONSULTA" | "DIAS";

export const DEGUSTACAO_PADRAO: DegustacaoKind = "CONSULTA";

export type DegustacaoSettings = {
  enabled: boolean;
  kind: DegustacaoKind;
  consultations: number;
  days: number;
  consultaValidDays: number;
  /** false: nada gravado ainda, vale o padrão do dono. */
  configured: boolean;
};

export class DegustacaoSettingsError extends Error {}

async function invoke<N extends EvaRpcName>(
  name: N,
  ...rest: EvaRpcArgsParam<N>
): Promise<unknown> {
  const { data, error } = await evaRpc(name, ...rest);
  if (error) {
    const message =
      typeof (error as { message?: unknown })?.message === "string"
        ? (error as { message: string }).message
        : "rpc_failed";
    throw new DegustacaoSettingsError(message);
  }
  return data;
}

const int = (value: unknown, fallback: number) =>
  typeof value === "number" && Number.isSafeInteger(value) && value > 0 ? value : fallback;

/** Lê a resposta do banco; modo desconhecido ou ausente vira o padrão (CONSULTA). */
export function parseDegustacaoSettings(value: unknown): DegustacaoSettings | null {
  if (!value || typeof value !== "object") return null;
  const row = value as Record<string, unknown>;
  if (row.allowed !== true) return null;
  const settings = (row.settings ?? {}) as Record<string, unknown>;
  return {
    enabled: row.enabled === true,
    kind: settings.kind === "DIAS" ? "DIAS" : DEGUSTACAO_PADRAO,
    consultations: int(settings.consultations, 1),
    days: int(settings.days, 7),
    consultaValidDays: int(settings.consultaValidDays, 30),
    configured: settings.configured === true,
  };
}

export function degustacaoModeText(
  settings: Pick<DegustacaoSettings, "kind" | "consultations" | "days" | "consultaValidDays">,
) {
  return settings.kind === "DIAS"
    ? `${settings.days} dias de acesso a partir da ativação do portal`
    : `${settings.consultations} consulta grátis (vale ${settings.consultaValidDays} dias para ser usada)`;
}

/** null quando quem chama não é a Diretoria. */
export async function fetchDegustacaoSettings(empresaId: string) {
  return parseDegustacaoSettings(
    await invoke("eva_clinic_degustacao_settings", { p_empresa: empresaId }),
  );
}

export async function setDegustacaoSettings(
  empresaId: string,
  kind: DegustacaoKind,
  days: number,
  reason: string,
) {
  const result = parseDegustacaoSettings(
    await invoke("eva_clinic_degustacao_settings_set", {
      p_empresa: empresaId,
      p_kind: kind,
      p_days: days,
      p_reason: reason,
    }),
  );
  if (!result) throw new DegustacaoSettingsError("clinic_degustacao_settings_invalid");
  return result;
}

export function degustacaoErrorText(failure: unknown) {
  const message = failure instanceof Error ? failure.message : "";
  if (message.includes("clinic_degustacao_disabled"))
    return "A degustação está desligada nesta empresa.";
  if (message.includes("clinic_degustacao_days_invalid")) return "Escolha de 1 a 30 dias.";
  if (message.includes("reason")) return "Escreva o motivo (pelo menos 3 letras).";
  return "Não foi possível salvar. Tente de novo.";
}

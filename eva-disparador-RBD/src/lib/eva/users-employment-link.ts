// Gestão de usuários (flag eva.users_employment_link): PAP (vendedor externo) e vínculo
// trabalhista por usuário. Lógica pura: o banco confere tudo de novo.
import { describeError } from "@/lib/eva/conversation-errors";
import { rec, str } from "@/lib/eva/json-parse";

export const USERS_EMPLOYMENT_LINK_FLAG = "eva.users_employment_link";
export const RPC_USER_WORK_LIST = "eva_user_work_profile_list";
export const RPC_USER_WORK_HISTORY = "eva_user_work_history";
export const RPC_USER_FIELD_MODE_SET = "eva_user_field_mode_set";
export const RPC_USER_EMPLOYMENT_SET = "eva_user_employment_set";

export const EMPLOYMENT_TYPES = ["CLT", "PJ", "MEI"] as const;
export type EmploymentType = (typeof EMPLOYMENT_TYPES)[number];

export const ONLY_C_LEVEL_TEXT = "Só a Diretoria altera";
export const NO_SELLER_PROFILE_TEXT = "Este usuário não tem perfil de vendedor nesta empresa.";

export type Employment = {
  type: EmploymentType;
  startedAt: string;
  cnpj: string | null;
  updatedAt: string | null;
  updatedBy: string | null;
  updatedByName: string | null;
};

export type WorkUser = {
  userId: string;
  name: string;
  email: string;
  role: string;
  active: boolean;
  hasSellerProfile: boolean;
  businessUnitMissing?: boolean;
  sellerActive: boolean;
  workMode: "internal" | "home_office" | "field" | null;
  fieldEnabled: boolean;
  commissionEmploymentType: string | null;
  employment: Employment | null;
};

export type WorkList = { empresaId: string; canEdit: boolean; users: WorkUser[] };

export type WorkHistoryEntry = {
  id: string;
  kind: "field_mode" | "employment";
  before: Record<string, unknown> | null;
  after: Record<string, unknown>;
  reason: string | null;
  actorName: string | null;
  createdAt: string | null;
};

const isEmploymentType = (value: unknown): value is EmploymentType =>
  typeof value === "string" && (EMPLOYMENT_TYPES as readonly string[]).includes(value);

function parseEmployment(raw: unknown): Employment | null {
  const r = rec(raw);
  if (!isEmploymentType(r.type)) return null;
  return {
    type: r.type,
    startedAt: str(r.startedAt) ?? "",
    cnpj: str(r.cnpj),
    updatedAt: str(r.updatedAt),
    updatedBy: str(r.updatedBy),
    updatedByName: str(r.updatedByName),
  };
}

export function parseWorkList(raw: unknown): WorkList | null {
  const r = rec(raw);
  if (!Array.isArray(r.users)) return null;
  const users: WorkUser[] = [];
  for (const item of r.users) {
    const u = rec(item);
    const userId = str(u.userId);
    if (!userId) continue;
    const mode = u.workMode;
    users.push({
      userId,
      name: str(u.name) ?? "",
      email: str(u.email) ?? "",
      role: str(u.role) ?? "",
      active: u.active !== false,
      hasSellerProfile: u.hasSellerProfile === true,
      businessUnitMissing: u.businessUnitMissing === true,
      sellerActive: u.sellerActive === true,
      workMode: mode === "internal" || mode === "home_office" || mode === "field" ? mode : null,
      fieldEnabled: u.fieldEnabled === true,
      commissionEmploymentType: str(u.commissionEmploymentType),
      employment: parseEmployment(u.employment),
    });
  }
  return { empresaId: str(r.empresaId) ?? "", canEdit: r.canEdit === true, users };
}

export function parseWorkHistory(raw: unknown): WorkHistoryEntry[] {
  if (!Array.isArray(raw)) return [];
  return raw.flatMap((item) => {
    const r = rec(item);
    const id = str(r.id);
    const kind = r.kind === "field_mode" || r.kind === "employment" ? r.kind : null;
    if (!id || !kind) return [];
    return [
      {
        id,
        kind,
        before: r.before && typeof r.before === "object" ? rec(r.before) : null,
        after: rec(r.after),
        reason: str(r.reason),
        actorName: str(r.actorName),
        createdAt: str(r.createdAt),
      },
    ];
  });
}

export const digitsOnly = (value: string) => value.replace(/\D/g, "");

/** Só dígitos, no máximo 14. */
export function normalizeCnpj(value: string): string {
  return digitsOnly(value).slice(0, 14);
}

/** 14 dígitos e não todos iguais (o banco confere de novo). */
export function isValidCnpj(value: string): boolean {
  const digits = digitsOnly(value);
  return digits.length === 14 && !/^(\d)\1{13}$/.test(digits);
}

/** 00.000.000/0000-00; incompleto formata até onde der. */
export function formatCnpj(value: string): string {
  const d = normalizeCnpj(value);
  const parts = [d.slice(0, 2), d.slice(2, 5), d.slice(5, 8), d.slice(8, 12), d.slice(12, 14)];
  let out = parts[0];
  if (parts[1]) out += `.${parts[1]}`;
  if (parts[2]) out += `.${parts[2]}`;
  if (parts[3]) out += `/${parts[3]}`;
  if (parts[4]) out += `-${parts[4]}`;
  return out;
}

/** Só PJ e MEI têm CNPJ. */
export const typeUsesCnpj = (type: EmploymentType) => type === "PJ" || type === "MEI";

export function normalizeCommissionType(value: string | null | undefined): string | null {
  const v = (value ?? "").trim().toUpperCase();
  if (!v) return null;
  return v === "PJ_HOME_OFFICE" ? "PJ" : v;
}

/** Tipo da comissão quando difere do vínculo (senão null). Sem vínculo ou sem tipo: sem aviso. */
export function commissionDivergence(user: WorkUser): string | null {
  const commission = normalizeCommissionType(user.commissionEmploymentType);
  if (!commission || !user.employment) return null;
  return commission === user.employment.type ? null : commission;
}

export type EmploymentDraft = { type: EmploymentType | ""; startedAt: string; cnpj: string };

export function draftFromEmployment(employment: Employment | null): EmploymentDraft {
  return {
    type: employment?.type ?? "",
    startedAt: employment?.startedAt ?? "",
    cnpj: employment?.cnpj ? formatCnpj(employment.cnpj) : "",
  };
}

/** Texto do erro de validação do rascunho, ou null quando pode salvar. */
export function validateEmploymentDraft(draft: EmploymentDraft): string | null {
  if (!draft.type) return "Escolha o vínculo: CLT, PJ ou MEI.";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.startedAt) || Number.isNaN(Date.parse(draft.startedAt))) {
    return "Informe a data de início.";
  }
  if (typeUsesCnpj(draft.type) && draft.cnpj.trim() && !isValidCnpj(draft.cnpj)) {
    return "CNPJ inválido: informe 14 dígitos.";
  }
  return null;
}

export function employmentRpcArgs(empresaId: string, userId: string, draft: EmploymentDraft) {
  const uses = draft.type !== "" && typeUsesCnpj(draft.type);
  const cnpj = uses ? normalizeCnpj(draft.cnpj) : "";
  return {
    p_empresa_id: empresaId,
    p_user_id: userId,
    p_employment_type: draft.type,
    p_started_at: draft.startedAt,
    p_cnpj: cnpj || null,
  };
}

export type Seal = { key: string; label: string };

/** Módulos que convivem no mesmo usuário: papel, vendedor interno/home office e PAP. */
export function moduleSeals(user: WorkUser, roleLabel: (role: string) => string): Seal[] {
  const seals: Seal[] = [];
  if (user.role) seals.push({ key: "role", label: roleLabel(user.role) });
  if (user.hasSellerProfile && !user.fieldEnabled) {
    seals.push(
      user.workMode === "home_office"
        ? { key: "home_office", label: "Home office" }
        : { key: "internal", label: "Vendedor interno" },
    );
  }
  if (user.fieldEnabled) seals.push({ key: "pap", label: "PAP" });
  return seals;
}

const HINT_TEXT: Record<string, string> = {
  c_level_only: ONLY_C_LEVEL_TEXT,
  flag_off: "Este recurso ainda não está liberado para a sua empresa.",
  seller_profile_missing: NO_SELLER_PROFILE_TEXT,
  employment_link_missing: "Marque o vínculo (CLT, PJ ou MEI) antes de ligar o PAP.",
  member_inactive: "Só é possível criar o perfil de vendedor de membro ativo.",
  invalid_type: "Vínculo inválido: use CLT, PJ ou MEI.",
  invalid_start: "Data de início inválida.",
  invalid_cnpj: "CNPJ inválido: informe 14 dígitos.",
  not_member: "Este usuário não pertence a esta empresa.",
};

/** Mensagem em português para o erro da RPC (pela dica do banco; senão pela própria mensagem). */
export function workErrorMessage(
  error: { message?: string; hint?: string } | null | undefined,
  fallback: string,
): string {
  const hint = error?.hint ?? "";
  if (HINT_TEXT[hint]) return HINT_TEXT[hint];
  return describeError(error, fallback);
}

export function formatDateBr(iso: string | null | undefined): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(iso ?? "");
  return m ? `${m[3]}/${m[2]}/${m[1]}` : "";
}

export function formatDateTimeBr(iso: string | null | undefined): string {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  return date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}

/** Uma linha do histórico, ex.: "PAP: desligado → ligado" ou "Vínculo: CLT → PJ". */
export function describeHistoryEntry(entry: WorkHistoryEntry): string {
  if (entry.kind === "field_mode") {
    const state = (v: Record<string, unknown> | null) =>
      v ? (v.workMode === "field" ? "ligado" : "desligado") : "sem registro";
    return `PAP: ${state(entry.before)} → ${state(entry.after)}`;
  }
  const label = (v: Record<string, unknown> | null) => {
    if (!v) return "sem registro";
    const type = str(v.type) ?? "?";
    const start = formatDateBr(str(v.startedAt));
    const cnpj = str(v.cnpj);
    return `${type}${start ? ` (início ${start})` : ""}${cnpj ? ` CNPJ ${formatCnpj(cnpj)}` : ""}`;
  };
  return `Vínculo: ${label(entry.before)} → ${label(entry.after)}`;
}

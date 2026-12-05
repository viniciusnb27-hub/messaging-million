import type { TeamListRow } from "../repositories/platform";
import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Equipe comercial com o banco conectado (migration 202610180020_luto_sellers).
 *
 * A tela chama as funções do banco direto (supabase.rpc), sem Edge Function:
 * os comandos só mexem em tabelas do próprio banco, não guardam segredo nem
 * chamam serviço externo. Empresa e permissão (administrador ou gestor
 * comercial) são conferidas dentro de cada função SECURITY DEFINER com o login
 * de quem chama. É o mesmo padrão de payment-settings e da régua de cobrança,
 * e não exige bloco novo no supabase/config.toml nem entrada na lista de deploy.
 *
 * Na demonstração (env.useMocks) nada aqui é chamado: a tela mantém o estado
 * local de sempre.
 */

export const SALES_TEAM_CONTEXT_RPC = "sales_team_context";
export const CREATE_SELLER_RPC = "command_create_seller";
export const UPDATE_SELLER_RPC = "command_update_seller";
export const SET_SELLER_STATUS_RPC = "command_set_seller_status";
export const ASSIGN_SELLER_SUPERVISOR_RPC = "command_assign_seller_supervisor";
export const TRANSFER_SELLER_PORTFOLIO_RPC = "command_transfer_seller_portfolio";
export const LINK_SELLER_ACCESS_RPC = "command_link_seller_access";

export type SellerTeamRole = "SELLER" | "SUPERVISOR";
export type SellerStatus = "ACTIVE" | "SUSPENDED" | "INACTIVE";
export type SellerAccessResult = "NONE" | "LINKED" | "UNLINKED" | "UNCHANGED" | "NOT_FOUND";

export const MANAGE_PERMISSION_MESSAGE =
  "Só o administrador ou o gestor comercial pode alterar a equipe comercial.";

export interface SalesTeamContext {
  organizationId: string;
  canManage: boolean;
  currentSellerId: string | null;
  teams: Array<{ id: string; name: string }>;
}

export interface SellerCommandResult {
  sellerId: string;
  organizationId: string;
  fullName: string;
  referralCode: string;
  status: SellerStatus;
  teamName: string | null;
  teamRole: SellerTeamRole;
  supervisorSellerId: string | null;
  accessLinked: boolean;
  portfolioCount: number;
  accessStatus?: SellerAccessResult;
  changed?: boolean;
  changedFields?: string[];
}

export interface PortfolioTransferResult {
  fromSellerId: string;
  toSellerId: string;
  transferredCount: number;
}

export interface CreateSellerInput {
  organizationId: string;
  fullName: string;
  teamRole: SellerTeamRole;
  teamName?: string;
  supervisorSellerId?: string;
  referralCode?: string;
  accessEmail?: string;
  idempotencyKey?: string;
}

export interface UpdateSellerInput {
  sellerId: string;
  fullName?: string;
  referralCode?: string;
  teamName?: string;
  teamRole?: SellerTeamRole;
}

/** Formulário de novo vendedor no modo conectado. */
export interface ConnectedSellerForm {
  name: string;
  email: string;
  team: string;
  supervisor: string;
  referralCode: string;
  teamRole: SellerTeamRole;
}

export type ConnectedSellerErrors = Partial<Record<keyof ConnectedSellerForm, string>>;

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const REFERRAL_PATTERN = /^[A-Za-z0-9_-]{3,30}$/;

function text(value: unknown): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint") return String(value);
  return "";
}

function optionalText(value: unknown): string | undefined {
  const result = text(value);
  return result ? result : undefined;
}

function numberValue(value: unknown): number {
  const parsed = Number(value ?? 0);
  return Number.isFinite(parsed) ? parsed : 0;
}

/** Situação do vendedor no banco (inglês) para o código que a tela usa. */
export function teamStatusFromSeller(status: unknown): string {
  const code = text(status).toUpperCase();
  if (code === "ACTIVE") return "ATIVO";
  if (code === "SUSPENDED" || code === "INACTIVE") return "INATIVO";
  return text(status);
}

/** Linha de gestor.v_team_summary para a lista da tela. */
export function mapTeamSummaryRow(row: Record<string, unknown>): TeamListRow {
  const teamRole = text(row.team_role).toUpperCase() === "SUPERVISOR" ? "SUPERVISOR" : "SELLER";
  const teamName = text(row.team_name);
  return {
    id: text(row.id),
    name: text(row.full_name),
    role: teamRole === "SUPERVISOR" ? "Supervisor" : "Vendedor",
    team: teamName || "Sem equipe",
    referral: text(row.referral_code),
    sales: numberValue(row.sales_this_month),
    status: teamStatusFromSeller(row.status),
    organizationId: optionalText(row.organization_id),
    sellerStatus: optionalText(row.status)?.toUpperCase(),
    teamId: optionalText(row.team_id),
    teamName: teamName || undefined,
    teamRole,
    supervisorId: optionalText(row.supervisor_seller_id),
    supervisorName: optionalText(row.supervisor_name),
    accessLinked: row.access_linked === true,
    accessStatus: optionalText(row.access_status),
    portfolioCount: numberValue(row.portfolio_count),
    employeeNumber: optionalText(row.employee_number),
  };
}

export function mapSalesTeamContext(value: unknown): SalesTeamContext {
  const data = (value && typeof value === "object" ? value : {}) as Record<string, unknown>;
  const teams = Array.isArray(data.teams) ? (data.teams as unknown[]) : [];
  return {
    organizationId: text(data.organizationId),
    canManage: data.canManage === true,
    currentSellerId: optionalText(data.currentSellerId) ?? null,
    teams: teams
      .map((item) => (item && typeof item === "object" ? (item as Record<string, unknown>) : {}))
      .map((item) => ({ id: text(item.id), name: text(item.name) }))
      .filter((item) => item.id && item.name),
  };
}

export function validateConnectedSeller(form: ConnectedSellerForm): ConnectedSellerErrors {
  const errors: ConnectedSellerErrors = {};
  const name = form.name.trim();
  if (name.length < 3 || name.length > 120) errors.name = "Informe o nome completo.";
  const email = form.email.trim();
  if (email && !EMAIL_PATTERN.test(email)) errors.email = "Informe um e-mail válido.";
  const code = form.referralCode.trim();
  if (code && !REFERRAL_PATTERN.test(code)) {
    errors.referralCode = "Use de 3 a 30 letras, números, - ou _, sem espaços.";
  }
  if (form.team.trim().length > 80) errors.team = "Use até 80 caracteres.";
  if (form.teamRole === "SUPERVISOR" && form.supervisor) {
    errors.supervisor = "Supervisor não tem supervisor.";
  }
  return errors;
}

export function newIdempotencyKey(): string {
  const random = globalThis.crypto?.randomUUID?.();
  return `sales-team-${random ?? `${Date.now()}-${Math.random().toString(36).slice(2)}`}`;
}

/** Monta o input de command_create_seller: campos vazios não vão. */
export function buildCreateSellerInput(
  organizationId: string,
  form: ConnectedSellerForm,
  idempotencyKey?: string,
): CreateSellerInput {
  const input: CreateSellerInput = {
    organizationId,
    fullName: form.name.trim(),
    teamRole: form.teamRole,
  };
  const team = form.team.trim();
  const code = form.referralCode.trim();
  const email = form.email.trim();
  if (team) input.teamName = team;
  if (code) input.referralCode = code.toUpperCase();
  if (email) input.accessEmail = email.toLowerCase();
  if (form.teamRole === "SELLER" && form.supervisor) input.supervisorSellerId = form.supervisor;
  if (idempotencyKey) input.idempotencyKey = idempotencyKey;
  return input;
}

/** Erro do banco em texto para a tela. As mensagens de regra já vêm em português. */
export function toTeamCommandError(value: unknown, fallback: string): Error {
  const record = value && typeof value === "object" ? (value as Record<string, unknown>) : {};
  const code = text(record.code);
  const message = value instanceof Error ? value.message : text(record.message);
  if (code === "42501") return new Error(MANAGE_PERMISSION_MESSAGE);
  if (code === "PGRST202") {
    return new Error("Os comandos da equipe ainda não foram instalados neste banco.");
  }
  return new Error(message.trim() ? message : fallback);
}

async function callTeamRpc<T>(
  name: string,
  input: Record<string, unknown>,
  fallback: string,
): Promise<T> {
  if (env.useMocks) throw new Error("Disponível só com o banco conectado.");
  const response = (await supabase.rpc(name, { input })) as { data: unknown; error: unknown };
  if (response.error) throw toTeamCommandError(response.error, fallback);
  return response.data as T;
}

export function salesTeamContextQueryKey(tenantSlug: string) {
  return ["sales-team-context", tenantSlug] as const;
}

export async function fetchSalesTeamContext(tenantSlug: string): Promise<SalesTeamContext> {
  const data = await callTeamRpc<unknown>(
    SALES_TEAM_CONTEXT_RPC,
    { tenantSlug },
    "Não foi possível conferir a permissão da equipe.",
  );
  return mapSalesTeamContext(data);
}

export function createSellerCommand(input: CreateSellerInput) {
  return callTeamRpc<SellerCommandResult>(
    CREATE_SELLER_RPC,
    { ...input },
    "Não foi possível cadastrar o vendedor.",
  );
}

export function updateSellerCommand(input: UpdateSellerInput) {
  return callTeamRpc<SellerCommandResult>(
    UPDATE_SELLER_RPC,
    { ...input },
    "Não foi possível salvar o cadastro.",
  );
}

export function setSellerStatusCommand(input: {
  sellerId: string;
  status: SellerStatus;
  reason?: string;
}) {
  const payload: Record<string, unknown> = { sellerId: input.sellerId, status: input.status };
  if (input.reason?.trim()) payload.reason = input.reason.trim();
  return callTeamRpc<SellerCommandResult>(
    SET_SELLER_STATUS_RPC,
    payload,
    "Não foi possível mudar a situação do vendedor.",
  );
}

export function assignSellerSupervisorCommand(input: {
  sellerId: string;
  supervisorSellerId: string | null;
}) {
  return callTeamRpc<SellerCommandResult>(
    ASSIGN_SELLER_SUPERVISOR_RPC,
    { sellerId: input.sellerId, supervisorSellerId: input.supervisorSellerId || null },
    "Não foi possível trocar o supervisor.",
  );
}

export function transferSellerPortfolioCommand(input: {
  fromSellerId: string;
  toSellerId: string;
  customerAccountIds?: string[];
  reason?: string;
}) {
  const payload: Record<string, unknown> = {
    fromSellerId: input.fromSellerId,
    toSellerId: input.toSellerId,
  };
  if (input.customerAccountIds?.length) payload.customerAccountIds = input.customerAccountIds;
  if (input.reason?.trim()) payload.reason = input.reason.trim();
  return callTeamRpc<PortfolioTransferResult>(
    TRANSFER_SELLER_PORTFOLIO_RPC,
    payload,
    "Não foi possível transferir a carteira.",
  );
}

export function linkSellerAccessCommand(
  input: { sellerId: string; email: string } | { sellerId: string; unlink: true },
) {
  const payload: Record<string, unknown> =
    "unlink" in input
      ? { sellerId: input.sellerId, unlink: true }
      : { sellerId: input.sellerId, email: input.email.trim().toLowerCase() };
  return callTeamRpc<SellerCommandResult>(
    LINK_SELLER_ACCESS_RPC,
    payload,
    "Não foi possível alterar a conta de acesso.",
  );
}

/** Texto do aviso depois de cadastrar um vendedor. */
export function createSellerNotice(
  result: Pick<SellerCommandResult, "referralCode" | "accessStatus">,
) {
  const base = `Vendedor cadastrado com o código ${result.referralCode}. Ele já pode ser escolhido no cadastro de clientes.`;
  if (result.accessStatus === "LINKED") return `${base} A conta de acesso ficou ligada.`;
  if (result.accessStatus === "NOT_FOUND") {
    return `${base} Ainda não há conta de acesso com esse e-mail nesta empresa; ela pode ser ligada depois, no perfil do vendedor.`;
  }
  return base;
}

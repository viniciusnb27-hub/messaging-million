// Gravação da carteira atual da Luto Cruzeiro do Sul (frente H25 / L25).
//
// A tela (Importações > Carteira do plano funerário) simula as planilhas da
// L10 no navegador e manda aqui só as famílias prontas. Esta função:
//   - confere de novo cada família (CPF com dígito, datas, valores, vínculos);
//   - troca o CPF pelo resumo com pepper e pela cópia cifrada (L17,
//     _shared/person-cpf.ts) e cifra telefone e e-mail. O CPF aberto nunca vai
//     para o banco e nunca aparece em mensagem ou log;
//   - chama os comandos da migration 202610200220 com service_role, passando o
//     usuário do JWT (actorProfileId). O banco confere a permissão: preparar
//     pede customers.write; aprovar, gravar, liberar cobrança e desfazer pedem
//     admin.full.
//
// Ações: stage (preparar, em partes), status, approve, commit, release,
// rollback. Nada aqui emite cobrança nem fala com o Asaas ou a LSX.
//
// Formato: o dos modelos da L10 (templates/imports/luto). O arquivo real da
// carteira ainda vai chegar do cliente (PENDENTE_CLIENTE).
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { jsonResponse, requestId } from "../_shared/gestor/http.ts";
import {
  cpfDigits,
  cpfSecretsFrom,
  protectCpf,
  type CpfSecrets,
} from "../_shared/gestor/person-cpf.ts";

export const MAX_FAMILIES_PER_STAGE = 200;
export const MAX_BODY_BYTES = 4_000_000;

export type LutoImportAction = "stage" | "status" | "approve" | "commit" | "release" | "rollback";
const ACTIONS: readonly LutoImportAction[] = [
  "stage",
  "status",
  "approve",
  "commit",
  "release",
  "rollback",
];

const RPC_BY_ACTION: Record<LutoImportAction, string> = {
  stage: "command_stage_luto_portfolio_import",
  status: "luto_portfolio_import_status",
  approve: "command_approve_luto_portfolio_import",
  commit: "command_commit_luto_portfolio_import",
  release: "command_release_luto_portfolio_billing",
  rollback: "command_rollback_luto_portfolio_import",
};

/** Erro de dado enviado. A mensagem nunca leva CPF. */
export class InvalidInput extends Error {
  readonly status: number;
  constructor(message: string, status = 422) {
    super(message);
    this.status = status;
  }
}

type Json = Record<string, unknown>;

function record(value: unknown): Json {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Json)
    : {};
}

function list(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function text(value: unknown): string {
  return typeof value === "string" ? value.trim() : typeof value === "number" ? String(value) : "";
}

export const validCpf = (value: string) => {
  const cpf = cpfDigits(value);
  if (cpf.length !== 11 || /^(.)\1{10}$/.test(cpf)) return false;
  const check = (length: number) => {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += Number(cpf[i]) * (length + 1 - i);
    const result = sum % 11 < 2 ? 0 : 11 - (sum % 11);
    return result === Number(cpf[length]);
  };
  return check(9) && check(10);
};

function isoDate(value: unknown, label: string, required: boolean): string | undefined {
  const raw = text(value);
  if (!raw) {
    if (required) throw new InvalidInput(`${label} é obrigatória.`);
    return undefined;
  }
  if (!/^\d{4}-\d{2}-\d{2}$/.test(raw)) throw new InvalidInput(`${label} inválida.`);
  const parsed = new Date(`${raw}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== raw) {
    throw new InvalidInput(`${label} inválida.`);
  }
  return raw;
}

function integer(
  value: unknown,
  label: string,
  options: { min?: number; max?: number; required?: boolean } = {},
): number | undefined {
  if (value === undefined || value === null || value === "") {
    if (options.required) throw new InvalidInput(`${label} é obrigatório.`);
    return undefined;
  }
  const number = typeof value === "number" ? value : Number(value);
  if (
    !Number.isSafeInteger(number) ||
    number < (options.min ?? 0) ||
    (options.max !== undefined && number > options.max)
  ) {
    throw new InvalidInput(`${label} inválido.`);
  }
  return number;
}

function boolean(value: unknown): boolean | undefined {
  return typeof value === "boolean" ? value : undefined;
}

function limited(value: unknown, label: string, min: number, max: number): string {
  const raw = text(value).replace(/\s+/g, " ");
  if (raw.length < min || raw.length > max) throw new InvalidInput(`${label} inválido.`);
  return raw;
}

function optionalText(value: unknown, max: number): string | undefined {
  const raw = text(value);
  return raw ? raw.slice(0, max) : undefined;
}

/** Tira chaves sem valor: o banco compara as famílias pela impressão digital. */
function compact<T extends Json>(value: T): T {
  return Object.fromEntries(Object.entries(value).filter(([, item]) => item !== undefined)) as T;
}

function maskPhone(value: string): string {
  return `${"*".repeat(Math.max(value.length - 4, 3))}${value.slice(-4)}`;
}

function maskEmail(value: string): string {
  const [local = "", domain = ""] = value.split("@");
  return domain ? `${local.slice(0, 2)}***@${domain}` : "***";
}

async function protectedContact(kind: "PHONE" | "EMAIL", value: string, key: string) {
  return {
    kind,
    valueCiphertext: await encryptJson({ value, type: kind }, key),
    valueHash: await sha256(value),
    valueMasked: kind === "PHONE" ? maskPhone(value) : maskEmail(value),
    isPrimary: kind === "PHONE",
  };
}

const CONTRACT_STATUSES = ["ATIVO", "SUSPENSO", "CANCELADO"] as const;

function contractInput(raw: unknown, where: string, today: string) {
  const contract = record(raw);
  const number = limited(contract.number, `${where}: número do contrato`, 1, 60);
  const at = `${where}, contrato ${number}`;
  const status = text(contract.status).toUpperCase();
  if (!CONTRACT_STATUSES.includes(status as (typeof CONTRACT_STATUSES)[number])) {
    throw new InvalidInput(`${at}: situação inválida.`);
  }
  const adhesionDate = isoDate(contract.adhesionDate, `${at}: data de adesão`, true)!;
  if (adhesionDate > today) throw new InvalidInput(`${at}: data de adesão no futuro.`);
  const cancellationDate =
    status === "CANCELADO"
      ? isoDate(contract.cancellationDate, `${at}: data de cancelamento`, true)
      : undefined;
  if (cancellationDate && cancellationDate < adhesionDate) {
    throw new InvalidInput(`${at}: cancelamento antes da adesão.`);
  }
  const plan = record(contract.plan);
  const planOut = compact({
    code: limited(plan.code, `${at}: código do plano`, 1, 60),
    name: limited(plan.name, `${at}: nome do plano`, 1, 160),
    monthlyCents: integer(plan.monthlyCents, `${at}: valor do plano`, { required: true }),
    adhesionCents: integer(plan.adhesionCents, `${at}: adesão`),
    adhesionInstallments: integer(plan.adhesionInstallments, `${at}: parcelas da adesão`, {
      min: 1,
      max: 60,
    }),
    maxDependents: integer(plan.maxDependents, `${at}: limite de dependentes`, { max: 99 }),
    graceDays: integer(plan.graceDays, `${at}: carência`, { max: 3650 }),
    includesTelemedicine: boolean(plan.includesTelemedicine),
  });
  const monthlyCents =
    integer(contract.monthlyCents, `${at}: valor mensal`) ?? (planOut.monthlyCents as number);
  const sellerRaw = record(contract.seller);
  const seller = text(sellerRaw.code)
    ? {
        code: limited(sellerRaw.code, `${at}: código do vendedor`, 1, 60).toUpperCase(),
        name: limited(sellerRaw.name, `${at}: nome do vendedor`, 2, 120),
        active: sellerRaw.active !== false,
      }
    : undefined;

  const competences = new Set<string>();
  const installments = list(contract.installments).map((item) => {
    const installment = record(item);
    const competence = text(installment.competence);
    if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(competence)) {
      throw new InvalidInput(`${at}: competência inválida.`);
    }
    if (competences.has(competence)) throw new InvalidInput(`${at}: competência repetida.`);
    competences.add(competence);
    const amountCents = integer(installment.amountCents, `${at}: valor da mensalidade`, {
      required: true,
    })!;
    const paidCents = Math.min(
      integer(installment.paidCents, `${at}: valor pago`) ?? 0,
      amountCents,
    );
    const paidAt =
      paidCents > 0 ? isoDate(installment.paidAt, `${at}: data de pagamento`, true) : undefined;
    if (paidAt && paidAt > today) throw new InvalidInput(`${at}: pagamento no futuro.`);
    return compact({
      competence,
      dueDate: isoDate(installment.dueDate, `${at}: vencimento`, true),
      amountCents,
      paidCents,
      paidAt,
      paymentMethod: optionalText(installment.paymentMethod, 30),
    });
  });
  if (installments.length > 600) throw new InvalidInput(`${at}: mensalidades demais.`);

  const lateFee = integer(contract.lateFeeBasisPoints, `${at}: multa`, { max: 10000 });
  if (lateFee !== undefined && lateFee > 200) {
    throw new InvalidInput(`${at}: multa acima de 2% (limite do Código de Defesa do Consumidor).`);
  }

  return compact({
    number,
    status,
    adhesionDate,
    cancellationDate,
    dueDay: integer(contract.dueDay, `${at}: dia de vencimento`, {
      min: 1,
      max: 31,
      required: true,
    }),
    monthlyCents,
    paymentMethod: optionalText(contract.paymentMethod, 30),
    lateFeeBasisPoints: lateFee,
    lateInterestMonthlyBasisPoints: integer(
      contract.lateInterestMonthlyBasisPoints,
      `${at}: juros`,
      {
        max: 2000,
      },
    ),
    plan: planOut,
    seller,
    installments,
    sourceLine: integer(contract.sourceLine, `${at}: linha`),
  });
}

/**
 * Família da tela -> família protegida para o banco. CPF vira resumo com
 * pepper e cópia cifrada; telefone e e-mail viram cópia cifrada e máscara.
 */
export async function prepareFamily(
  raw: unknown,
  secrets: CpfSecrets,
  today: string,
): Promise<Json> {
  const family = record(raw);
  const familyCode = limited(family.familyCode, "Código da família", 1, 60);
  const where = `Família ${familyCode}`;
  const holder = record(family.holder);
  const holderName = limited(holder.name, `${where}: nome do titular`, 2, 160);
  const holderCpf = cpfDigits(text(holder.cpf));
  if (!validCpf(holderCpf)) throw new InvalidInput(`${where}: CPF do titular inválido.`);
  const holderBirth = isoDate(holder.birthDate, `${where}: data de nascimento do titular`, false);
  if (holderBirth && holderBirth > today) {
    throw new InvalidInput(`${where}: data de nascimento do titular no futuro.`);
  }
  const holderCpfProtected = await protectCpf(holderCpf, secrets);

  const contacts: Json[] = [];
  const phone = text(holder.phone).replace(/\D/g, "");
  if (phone) {
    if (phone.length < 10 || phone.length > 13) {
      throw new InvalidInput(`${where}: telefone do titular inválido.`);
    }
    contacts.push(await protectedContact("PHONE", phone, secrets.encryptionKey));
  }
  const email = text(holder.email).toLowerCase();
  if (email) {
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 160) {
      throw new InvalidInput(`${where}: e-mail do titular inválido.`);
    }
    contacts.push(await protectedContact("EMAIL", email, secrets.encryptionKey));
  }

  const addressRaw = record(family.address);
  const state = text(addressRaw.state).toUpperCase();
  const address =
    text(addressRaw.street) && text(addressRaw.city) && /^[A-Z]{2}$/.test(state)
      ? compact({
          street: limited(addressRaw.street, `${where}: rua`, 1, 160),
          number: optionalText(addressRaw.number, 20),
          complement: optionalText(addressRaw.complement, 80),
          neighborhood: optionalText(addressRaw.neighborhood, 80),
          city: limited(addressRaw.city, `${where}: cidade`, 1, 80),
          state,
          postalCode: text(addressRaw.postalCode).replace(/\D/g, "").slice(0, 8) || undefined,
        })
      : undefined;

  const seen = new Set<string>([holderCpf]);
  const dependentsRaw = list(family.dependents);
  if (dependentsRaw.length > 50) throw new InvalidInput(`${where}: dependentes demais.`);
  const dependents: Json[] = [];
  for (const item of dependentsRaw) {
    const dependent = record(item);
    const name = limited(dependent.name, `${where}: nome do dependente`, 2, 160);
    const birthDate = isoDate(dependent.birthDate, `${where}: nascimento do dependente`, true)!;
    if (birthDate > today) throw new InvalidInput(`${where}: nascimento do dependente no futuro.`);
    const cpf = cpfDigits(text(dependent.cpf));
    let cpfFields: Json = {};
    if (cpf) {
      if (!validCpf(cpf)) throw new InvalidInput(`${where}: CPF de dependente inválido.`);
      if (seen.has(cpf)) {
        throw new InvalidInput(`${where}: dependente repetido ou com o mesmo CPF do titular.`);
      }
      seen.add(cpf);
      const protectedCpf = await protectCpf(cpf, secrets);
      cpfFields = {
        cpfHash: protectedCpf.cpfHash,
        cpfCiphertext: protectedCpf.cpfCiphertext,
        cpfLast4: protectedCpf.cpfLast4,
      };
    }
    dependents.push(
      compact({
        fullName: name,
        birthDate,
        relationship: limited(dependent.relationship, `${where}: parentesco`, 1, 40).toUpperCase(),
        ...cpfFields,
        funeralCovered: dependent.funeralCovered !== false,
        telemedicineCovered: boolean(dependent.telemedicineCovered),
        includedAt: isoDate(dependent.includedAt, `${where}: data de inclusão`, false),
      }),
    );
  }

  const contractsRaw = list(family.contracts);
  if (contractsRaw.length > 20) throw new InvalidInput(`${where}: contratos demais.`);
  const contracts = contractsRaw.map((item) => contractInput(item, where, today));

  return compact({
    familyCode,
    sourceLine: integer(family.sourceLine, `${where}: linha`, { min: 1 }),
    holder: compact({
      fullName: holderName,
      birthDate: holderBirth,
      cpfHash: holderCpfProtected.cpfHash,
      cpfCiphertext: holderCpfProtected.cpfCiphertext,
      cpfLast4: holderCpfProtected.cpfLast4,
      contacts,
    }),
    address,
    dependents,
    contracts,
  });
}

function uuid(value: unknown, label: string): string {
  const raw = text(value).toLowerCase();
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(raw)) {
    throw new InvalidInput(`${label} inválido.`);
  }
  return raw;
}

/** Monta o input do comando SQL de cada ação. */
export async function buildCommandInput(
  action: LutoImportAction,
  body: Json,
  context: { organizationId: string; actorProfileId: string; requestId: string; today: string },
  env: { get(name: string): string | undefined },
): Promise<Json> {
  const base = {
    organizationId: context.organizationId,
    actorProfileId: context.actorProfileId,
    requestId: context.requestId,
  };
  if (action === "stage") {
    const families = list(body.families);
    if (families.length === 0 || families.length > MAX_FAMILIES_PER_STAGE) {
      throw new InvalidInput(`Envie de 1 a ${MAX_FAMILIES_PER_STAGE} famílias por vez.`);
    }
    const codes = new Set<string>();
    const secrets = cpfSecretsFrom(env);
    const prepared: Json[] = [];
    for (const family of families) {
      const item = await prepareFamily(family, secrets, context.today);
      const code = String(item.familyCode);
      if (codes.has(code)) throw new InvalidInput(`Família ${code} repetida no envio.`);
      codes.add(code);
      prepared.push(item);
    }
    const importJobId = text(body.importJobId);
    const fileSha256 = text(body.fileSha256).toLowerCase();
    if (!importJobId && !/^[0-9a-f]{64}$/.test(fileSha256)) {
      throw new InvalidInput("Identificação do arquivo inválida.");
    }
    return {
      ...base,
      ...(importJobId ? { importJobId: uuid(importJobId, "Lote") } : { fileSha256 }),
      fileName: optionalText(body.fileName, 200) ?? "carteira-luto.csv",
      report: compact({
        simulatedAt: isoDate(body.simulatedAt, "Data da simulação", false),
        totalFamilies: integer(body.totalFamilies, "Total de famílias"),
      }),
      families: prepared,
    };
  }
  const importJobId = uuid(body.importJobId, "Lote");
  if (action === "status" || action === "commit") return { ...base, importJobId };
  if (action === "approve") {
    const options = record(body.options);
    return {
      ...base,
      importJobId,
      expectedFamilies: integer(body.expectedFamilies, "Número de famílias", { required: true }),
      options: {
        createFutureBilling: options.createFutureBilling === true,
        releaseOpenInstallments: options.releaseOpenInstallments === true,
      },
    };
  }
  if (action === "release") {
    const numbers = list(body.contractNumbers).map((item) => limited(item, "Contrato", 1, 60));
    return compact({
      ...base,
      importJobId,
      openInstallments: body.openInstallments === true,
      futureBilling: body.futureBilling === true,
      contractNumbers: numbers.length > 0 ? numbers : undefined,
    });
  }
  return { ...base, importJobId, reason: limited(body.reason, "Motivo", 5, 500) };
}

/** Erro do banco -> resposta. Só as mensagens dos comandos (sem dado pessoal) passam. */
export function describeDatabaseError(error: unknown): { status: number; message: string } {
  const item = record(error);
  const code = text(item.code);
  const message = text(item.message);
  const known: Record<string, number> = {
    "22023": 422,
    "23505": 409,
    "42501": 403,
    "55000": 409,
    P0002: 404,
  };
  const status = known[code];
  if (!status) return { status: 500, message: "Não foi possível processar a importação." };
  if (!message || /duplicate key|violates|constraint|\(.*\)=\(/i.test(message)) {
    return {
      status,
      message:
        status === 409
          ? "Dados em conflito com o que já está gravado. Nada foi alterado."
          : "Não foi possível processar a importação.",
    };
  }
  return { status, message: message.slice(0, 500) };
}

export type LutoImportDependencies = {
  env: { get(name: string): string | undefined };
  /** Valida o JWT e devolve o usuário. */
  authenticate(request: Request): Promise<{ userId: string }>;
  /** Empresa do tenant, só se ela vende planos e o usuário é membro ativo. */
  resolveOrganization(tenantSlug: string, userId: string): Promise<string>;
  /** Chama o comando SQL com service_role. */
  rpc(name: string, input: Json): Promise<{ data: unknown; error: unknown }>;
  today(): string;
};

export function createLutoImportHandler(deps: LutoImportDependencies) {
  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);
    const fail = (status: number, message: string) =>
      jsonResponse({ error: { code: "REQUEST_ERROR", message, requestId: id } }, status);
    try {
      const length = Number(request.headers.get("content-length") ?? "0");
      if (length > MAX_BODY_BYTES)
        return fail(413, "Envio grande demais. Mande em partes menores.");
      const raw = await request.text();
      if (raw.length > MAX_BODY_BYTES)
        return fail(413, "Envio grande demais. Mande em partes menores.");
      let body: Json;
      try {
        body = record(JSON.parse(raw));
      } catch {
        return fail(400, "Envio inválido.");
      }
      const action = text(body.action) as LutoImportAction;
      if (!ACTIONS.includes(action)) return fail(400, "Ação inválida.");
      const tenantSlug = text(body.tenantSlug);
      if (!tenantSlug) return fail(400, "Empresa não informada.");

      const { userId } = await deps.authenticate(request);
      const organizationId = await deps.resolveOrganization(tenantSlug, userId);
      const input = await buildCommandInput(
        action,
        body,
        { organizationId, actorProfileId: userId, requestId: id, today: deps.today() },
        deps.env,
      );
      const { data, error } = await deps.rpc(RPC_BY_ACTION[action], input);
      if (error) {
        const described = describeDatabaseError(error);
        return fail(described.status, described.message);
      }
      return jsonResponse({ ok: true, result: data ?? {}, requestId: id }, 200);
    } catch (error) {
      if (error instanceof InvalidInput) return fail(error.status, error.message);
      // Nunca registra o corpo nem o erro (podem ter CPF): só a resposta genérica.
      return fail(500, "Não foi possível processar a importação.");
    }
  };
}

/** Data de hoje em São Paulo (aaaa-mm-dd). */
export function todayInSaoPaulo(now = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

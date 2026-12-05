// Dados completos (decifrados) de um contrato de veículo para a minuta.
//
// POST { agreementId } com o JWT do usuário (verify_jwt = true).
//
// 1. gestor.command_record_contract_data_access, chamado com o JWT do usuário,
//    confere que o acordo é de uma organização em que ele tem contracts.read,
//    contracts.write ou assets.read e grava o acesso em audit_logs (EXPORT).
//    Sem isso, nada é lido nem decifrado.
// 2. As linhas do acordo são lidas com service_role, sempre filtradas pela
//    organização autorizada.
// 3. Placa, Renavam, chassi, CPF/CNPJ, CNH e CNPJ do vendedor são decifrados
//    aqui, com a mesma GESTOR_DATA_ENCRYPTION_KEY que os cifrou (asset-operations).
//    Cifras e hashes nunca saem da função.
import { gestorServe } from "../_shared/gestor/serve.ts";
import { decryptJson } from "../_shared/gestor/crypto.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import {
  buildContractData,
  parseAgreementId,
  type ContractRows,
  type Row,
} from "./contract-data.ts";

class HttpError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

const DETAIL_TABLE: Record<string, string> = {
  VEHICLE_SALE: "vehicle_sales",
  VEHICLE_RENTAL: "vehicle_rentals",
};

// deno-lint-ignore no-explicit-any
type Client = any;

async function single(
  client: Client,
  table: string,
  filters: Record<string, unknown>,
): Promise<Row | null> {
  if (Object.values(filters).some((value) => value === null || value === undefined)) return null;
  let query = client.from(table).select("*");
  for (const [column, value] of Object.entries(filters)) query = query.eq(column, value);
  const { data, error } = await query.maybeSingle();
  if (error) throw new Error(`Falha ao ler ${table}.`);
  return (data as Row | null) ?? null;
}

/**
 * Plano original do acordo (termos gravados no cadastro). Depois da
 * 202610170011 o acordo pode ter planos de renegociação e cobranças avulsas;
 * a minuta usa o primeiro plano não avulso.
 */
async function originalPlan(
  client: Client,
  organizationId: string,
  agreementId: string,
): Promise<Row | null> {
  const { data, error } = await client
    .from("receivable_plans")
    .select("*")
    .eq("agreement_id", agreementId)
    .eq("organization_id", organizationId)
    .neq("schedule_type", "STANDALONE_CHARGE")
    .order("created_at", { ascending: true })
    .limit(1);
  if (error) throw new Error("Falha ao ler receivable_plans.");
  return ((data as Row[] | null) ?? [])[0] ?? null;
}

async function loadRows(
  client: Client,
  organizationId: string,
  agreementId: string,
): Promise<ContractRows> {
  const agreement = await single(client, "asset_agreements", {
    id: agreementId,
    organization_id: organizationId,
  });
  if (!agreement) throw new HttpError(404, "Acordo não encontrado.");
  const detailTable = DETAIL_TABLE[String(agreement.agreement_type)];
  if (!detailTable) throw new HttpError(422, "O acordo não é um contrato de veículo.");

  const scoped = { organization_id: organizationId };
  const [detail, organization, asset, vehicle, plan] = await Promise.all([
    single(client, detailTable, { agreement_id: agreementId, ...scoped }),
    single(client, "organizations", { id: organizationId }),
    single(client, "business_assets", { id: agreement.asset_id, ...scoped }),
    single(client, "vehicles", { asset_id: agreement.asset_id, ...scoped }),
    originalPlan(client, organizationId, agreementId),
  ]);
  if (!detail) throw new HttpError(404, "Dados da venda ou locação não encontrados.");

  const counterpartyId =
    detailTable === "vehicle_rentals"
      ? (detail.driver_counterparty_id ?? agreement.counterparty_id)
      : agreement.counterparty_id;
  const counterparty = await single(client, "counterparties", { id: counterpartyId, ...scoped });
  return { agreement, organization, counterparty, asset, vehicle, detail, plan };
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = (await request.json().catch(() => ({}))) as Record<string, unknown>;
    let agreementId: string;
    try {
      agreementId = parseAgreementId(body.agreementId);
    } catch (error) {
      throw new HttpError(422, error instanceof Error ? error.message : "agreementId inválido.");
    }

    const encryptionKey = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
    if (!encryptionKey) throw new Error("GESTOR_DATA_ENCRYPTION_KEY não configurada.");

    const userClient = authenticatedClient(request);
    const { data: authData, error: authError } = await userClient.auth.getUser();
    if (authError || !authData.user) throw new HttpError(401, "Sessão inválida.");

    // Autoriza e audita antes de ler qualquer dado cifrado.
    const { data: access, error: accessError } = await userClient.rpc(
      "command_record_contract_data_access",
      { input: { agreementId, requestId: id } },
    );
    if (accessError) {
      if (accessError.code === "42501") {
        throw new HttpError(403, "Acordo não encontrado ou sem permissão de contratos.");
      }
      if (accessError.code === "22023") throw new HttpError(422, "agreementId inválido.");
      throw new Error("Falha ao registrar o acesso ao contrato.");
    }
    const organizationId = String((access as Record<string, unknown> | null)?.organizationId ?? "");
    if (!organizationId) throw new Error("Organização do acordo não identificada.");

    const rows = await loadRows(serviceClient(), organizationId, agreementId);
    const contract = await buildContractData(rows, (ciphertext) =>
      decryptJson(ciphertext, encryptionKey),
    );
    return jsonResponse({ ok: true, contract, requestId: id }, 200, {
      "cache-control": "no-store",
    });
  } catch (error) {
    if (error instanceof HttpError) return errorResponse(error, id, error.status);
    return errorResponse(error, id, 500);
  }
});

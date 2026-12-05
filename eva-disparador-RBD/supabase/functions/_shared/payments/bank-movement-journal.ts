import { type BankingConnection, BankingUnavailableError } from "./banking-provider.ts";
import type {
  PaglogJournalClaim,
  PaglogMovementJournal,
  SettledMovement,
} from "./paglog-banking-provider.ts";
import { objectAt, textAt } from "./paglog-client.ts";
import type { BankRpcClient } from "./paglog-connection.ts";

// Diário durável sobre eva_bank_movement_claim e eva_bank_movement_settle, com escopo na conexão.
//
// Falha do banco de dados no claim sobe como erro: nada foi enviado ainda. `amountCents` viaja como
// texto, porque bigint não cabe em número de JSON. `raw` nunca sai daqui: a resposta do provedor
// pode repetir dado do destino, e o diário não guarda isso.

const SETTLED_STATUSES: ReadonlySet<unknown> = new Set([
  "PROCESSING",
  "COMPLETED",
  "REVERSED",
  "REJECTED",
]);

function readMovement(value: unknown): SettledMovement | undefined {
  if (value === undefined || value === null) return undefined;
  const stored = objectAt(value);
  const amount = textAt(stored?.amountCents);
  if (!stored || !SETTLED_STATUSES.has(stored.status) || !amount || !/^\d+$/.test(amount)) {
    throw new BankingUnavailableError("Movimento do diário ilegível.");
  }
  return { ...stored, amountCents: BigInt(amount), raw: {} } as unknown as SettledMovement;
}

function readClaim(data: unknown): PaglogJournalClaim {
  const claim = objectAt(data);
  if (claim?.state === "CLAIMED") return { state: "CLAIMED" };
  const fingerprint = textAt(claim?.fingerprint);
  if (claim?.state !== "EXISTING" || !fingerprint) {
    throw new BankingUnavailableError("Resposta do diário ilegível.");
  }
  const movement = readMovement(claim.movement);
  return { state: "EXISTING", fingerprint, ...(movement ? { movement } : {}) };
}

export function createBankMovementJournal(
  service: BankRpcClient,
  connection: BankingConnection,
): PaglogMovementJournal {
  const scope = {
    p_empresa_id: connection.empresaId,
    p_provider: connection.providerCode,
    p_environment: connection.environment,
  };
  return {
    async claim(idempotencyKey, fingerprint) {
      const { data, error } = await service.rpc("eva_bank_movement_claim", {
        ...scope,
        p_idempotency_key: idempotencyKey,
        p_fingerprint: fingerprint,
      });
      if (error) throw new BankingUnavailableError("Diário de movimentos indisponível.");
      return readClaim(data);
    },
    async settle(idempotencyKey, movement) {
      const { error } = await service.rpc("eva_bank_movement_settle", {
        ...scope,
        p_idempotency_key: idempotencyKey,
        p_movement: { ...movement, amountCents: movement.amountCents.toString(), raw: {} },
      });
      if (error) throw new BankingUnavailableError("Diário de movimentos indisponível.");
    },
  };
}

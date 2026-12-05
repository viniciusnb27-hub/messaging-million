import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  resolveWorkerBatchPlan,
  WORKER_DEFAULT_BATCH_SIZE,
  WORKER_DEFAULT_BUDGET_MS,
  WORKER_MAX_BATCH_SIZE,
  WORKER_MAX_BUDGET_MS,
} from "../../supabase/functions/_shared/inbound-worker-utils";

// Gargalo achado pela frente de escala: o agendador pede 1 job a cada 5 s
// (~12 respostas por minuto). O worker passa a reservar lotes por chamada.
describe("lote do process-message-worker", () => {
  it("o pedido de 1 job do agendador vira o lote padrão", () => {
    expect(resolveWorkerBatchPlan(1, undefined, undefined)).toEqual({
      batchSize: WORKER_DEFAULT_BATCH_SIZE,
      budgetMs: WORKER_DEFAULT_BUDGET_MS,
    });
  });

  it("o lote e o orçamento são configuráveis e limitados", () => {
    expect(resolveWorkerBatchPlan(1, "4", "5000")).toEqual({ batchSize: 4, budgetMs: 5000 });
    expect(resolveWorkerBatchPlan(1, "999", "999999")).toEqual({
      batchSize: WORKER_MAX_BATCH_SIZE,
      budgetMs: WORKER_MAX_BUDGET_MS,
    });
    expect(resolveWorkerBatchPlan(1, "0", "-5")).toEqual({ batchSize: 1, budgetMs: 0 });
    expect(resolveWorkerBatchPlan(1, "abc", "")).toEqual({
      batchSize: WORKER_DEFAULT_BATCH_SIZE,
      budgetMs: WORKER_DEFAULT_BUDGET_MS,
    });
  });

  it("um pedido maior que o configurado é respeitado", () => {
    expect(resolveWorkerBatchPlan(20, "4", undefined).batchSize).toBe(20);
  });

  it("o worker repete lotes até esvaziar a fila ou estourar o orçamento", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    expect(worker).toContain("p_limit: plan.batchSize");
    expect(worker).toContain("batch.length < plan.batchSize");
    expect(worker).toContain("Date.now() - startedAt >= plan.budgetMs");
    // Recuperação de um job específico continua sendo de um só job.
    expect(worker).toContain("? { batchSize: 1, budgetMs: 0 }");
    // A ordem por conversa e o "um lead por vez" vêm do claim canônico.
    expect(worker).toContain('supabase.rpc("claim_agent_message_jobs"');
  });

  it("o claim em produção devolve um job por conversa e nenhum de conversa em processamento", () => {
    const migration = readFileSync(
      "supabase/migrations/20260915043241_eva_receptive_text_continuous_activation.sql",
      "utf8",
    );
    expect(migration.toLowerCase()).toContain("partition by job.conversation_id");
    expect(migration).toContain("conversation_position = 1");
    expect(migration).toContain("processing.status = 'processing'");
    expect(migration.toLowerCase()).toContain("skip locked");
  });
});

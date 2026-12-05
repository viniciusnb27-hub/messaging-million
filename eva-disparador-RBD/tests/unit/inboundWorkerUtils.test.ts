import { describe, expect, it } from "vitest";
import {
  MAX_AGENT_JOB_RETRY_DELAY_MS,
  buildAgentMessageJobFailure,
  computeAgentMessageRetryDelayMs,
} from "../../supabase/functions/_shared/inbound-worker-utils";

describe("inbound worker retry utils", () => {
  it("backs off exponentially and caps the delay", () => {
    expect(computeAgentMessageRetryDelayMs(1)).toBe(30_000);
    expect(computeAgentMessageRetryDelayMs(2)).toBe(60_000);
    expect(computeAgentMessageRetryDelayMs(3)).toBe(120_000);
    expect(computeAgentMessageRetryDelayMs(10)).toBe(MAX_AGENT_JOB_RETRY_DELAY_MS);
  });

  it("stores sanitized worker failures", () => {
    expect(buildAgentMessageJobFailure("missing_message")).toEqual({
      errorCategory: "missing_message",
      safeError: "A mensagem de entrada não está mais disponível.",
    });
    expect(buildAgentMessageJobFailure("process_message_http_error", 503)).toEqual({
      errorCategory: "process_message_http_error",
      safeError: "process-message respondeu com status 503.",
    });
    expect(buildAgentMessageJobFailure("process_message_chip_unavailable", 503)).toEqual({
      errorCategory: "process_message_chip_unavailable",
      safeError: "Nenhum chip do grupo pôde enviar a resposta; nova tentativa quando um voltar.",
    });
    expect(buildAgentMessageJobFailure("unexpected")).toEqual({
      errorCategory: "internal_error",
      safeError: "Falha interna ao processar o job de mensagem.",
    });
  });
});

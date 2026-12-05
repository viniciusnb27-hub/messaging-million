import { describe, expect, it } from "vitest";
import {
  EVENT_MESSAGES,
  REASON_MESSAGES,
  REASON_PREFIX_MESSAGES,
  describeFailure,
  failureSentence,
} from "../../supabase/functions/_shared/failure-messages";

describe("catálogo de frases de falha", () => {
  const todas = [
    ...Object.entries(REASON_MESSAGES),
    ...Object.entries(REASON_PREFIX_MESSAGES),
    ...Object.entries(EVENT_MESSAGES),
  ];

  it("toda frase é curta, em português e sem dado pessoal", () => {
    for (const [codigo, { texto, acao }] of todas) {
      const frase = `${texto} ${acao ?? ""}`;
      expect(frase.length, codigo).toBeLessThan(300);
      expect(texto.endsWith("."), codigo).toBe(true);
      expect(frase, codigo).not.toMatch(/\d{6,}|@|eyJ/);
    }
  });

  it("resolve por motivo, depois evento, depois prefixo, e avisa quando não conhece", () => {
    expect(describeFailure("lsx_outcome_unknown").conhecido).toBe(true);
    expect(describeFailure("zzz", "asaas_webhook_rejected").texto).toContain("Asaas");
    expect(describeFailure("rpc_error_pgrst116").texto).toContain("banco");
    expect(describeFailure("zzz_nao_existe").conhecido).toBe(false);
    expect(failureSentence("lsx_outcome_unknown")).toContain("Reenviar cadastro para a LSX");
  });
});

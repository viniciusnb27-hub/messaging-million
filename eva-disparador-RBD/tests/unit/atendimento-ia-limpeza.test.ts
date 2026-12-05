import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// Limpeza da frente 12: os três provedores de IA tinham um "for" de 4 voltas que
// sempre saía na primeira (sobra de um laço de ferramentas removido). Cada
// provedor continua com exatamente uma chamada por resposta.
describe("process-message: uma chamada de IA por provedor", () => {
  const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
  const start = source.indexOf('} else if (agent.llm_provider === "claude") {');
  const end = source.indexOf("const recordReplyUsage", start);
  const block = source.slice(start, end);

  it("sem o laço morto", () => {
    expect(block).not.toContain("for (let iter = 0; iter < 4; iter++)");
    expect(block).not.toContain("break;");
  });

  it("as três chamadas seguem pela fronteira que remove CPF", () => {
    expect(
      block.match(/fetchRedactedLlmPayload\(\s*(?:withEconomyModelFallback\(fetch\)|fetch),/g),
    ).toHaveLength(3);
    expect(block.match(/redactCpfCandidatesInHistory\(messages\)/g)).toHaveLength(3);
  });
});

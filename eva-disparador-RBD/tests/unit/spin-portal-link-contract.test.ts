import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

// O SPIN receptivo (chip01) fecha a venda mandando o link do portal, onde o cliente faz
// o cadastro, a consulta grátis e paga (PIX/cartão). O link é gerado pelo servidor a partir
// do marcador; o modelo nunca escreve o endereço.
describe("receptive SPIN sends the portal link to buy", () => {
  it("tells receptive and campaign-reply agents to use the marker to contract or try", async () => {
    const source = await readProjectFile("supabase/functions/process-message/index.ts");
    const block = source.slice(
      source.indexOf("const campaignSalesHandoff ="),
      source.indexOf("const historyContainsCpf ="),
    );
    expect(block).toContain(
      '(agentFull?.type === "receptive" || campaignSalesHandoff) && clinicCfg?.enabled',
    );
    expect(block).toContain("Emita OPEN_EVA_PATIENT_REGISTRATION");
    expect(block).toContain("quiser contratar um plano, use o mesmo marcador");
    expect(block).not.toContain("if (campaignSalesHandoff) {");
  });

  it("turns the marker into a server-signed portal link, never LLM prose", async () => {
    const source = await readProjectFile("supabase/functions/process-message/index.ts");
    expect(source).toContain("eva_patient_first_access_whatsapp_issue");
    expect(source).toContain("/entrada-clinica?challenge=");
  });
});

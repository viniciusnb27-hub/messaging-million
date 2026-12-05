import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { compileAgentPrompt } from "../../src/lib/compilePrompt";

describe("clinic video-link prompt contract", () => {
  it("routes existing-patient doctor requests to a new, authorized video-link issuance", () => {
    const prompt = compileAgentPrompt({
      type: "receptive",
      agent_persona_name: "Suporte MobiMedical",
      company_name: "MobiMedical",
      segment: "b2c",
      tone: "semi-formal",
      product_service_description: "Telemedicina",
      ai_restrictions: "",
      welcome_message: "Olá",
      first_prospecting_message: "",
      qualification_questions: [],
      objection_handlers: [],
      followup_start_message: 1,
      followup_max: 1,
      followup_interval_minutes: 60,
      ban_triggers: [],
      transfer_number: "",
      transfer_trigger: "after_all_questions",
      transfer_summary_template: "",
      clinic_enabled: true,
      clinic_pronto_atendimento_enabled: true,
      clinic_magic_link_enabled: true,
      clinic_required_fields: ["name", "cpf"],
      clinic_sla_minutes: 4,
    });

    expect(prompt).toContain("NOVA emissão individual de acesso direto à videochamada");
    expect(prompt).toContain("não reutilize links antigos");
    expect(prompt).toContain("nem envie link genérico do portal");
    expect(prompt).toContain("SEND_MAGIC_LINK");
    expect(prompt).toContain("não diga que a consulta foi iniciada sem receipt do backend");
    expect(prompt).toContain("O backend pedirá a confirmação do CPF cadastrado");
    expect(prompt).toContain("sem SET_LEAD_FIELD");
    // Flag eva.venda_pix_chat desligada: o prompt base nunca cita o marcador de PIX de plano.
    expect(prompt).not.toContain("OPEN_PLAN_CHECKOUT");
    expect(prompt).toContain("sem revelar se existe cadastro");
    // As 4 opções do pronto atendimento não podem virar "a lista de especialidades".
    expect(prompt).toContain("NÃO são a lista de especialidades");
  });

  it("agendamento usa a tabela única de preço e a lista ao vivo da LSX", () => {
    const prompt = compileAgentPrompt({
      type: "receptive",
      agent_persona_name: "Suporte MobiMedical",
      company_name: "MobiMedical",
      segment: "b2c",
      tone: "semi-formal",
      product_service_description: "Telemedicina",
      ai_restrictions: "",
      welcome_message: "Olá",
      first_prospecting_message: "",
      qualification_questions: [],
      objection_handlers: [],
      followup_start_message: 1,
      followup_max: 1,
      followup_interval_minutes: 60,
      ban_triggers: [],
      transfer_number: "",
      transfer_trigger: "after_all_questions",
      transfer_summary_template: "",
      clinic_enabled: true,
      clinic_scheduling_enabled: true,
      clinic_pricing_rules: [
        { label: "Antigo", original_price: 1, promo_price: 1, specialty_ids: [] },
      ],
      clinic_required_fields: ["name", "cpf"],
    });
    expect(prompt).toContain("Consulta com especialista: R$149,90; assinante: R$99,90");
    expect(prompt).toContain("Psicologia e Nutrição: R$75,00; assinante: R$49,90");
    expect(prompt).not.toContain("Antigo");
    expect(prompt).toContain("nunca diga quantas são");
  });

  it("redacts CPF-shaped values from every system prompt and history before any LLM request", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/process-message/index.ts"),
      "utf8",
    );
    expect(source).toContain("systemPrompt = redactCpfCandidatesForModel(systemPrompt)");
    expect(source).toContain("return redactCpfCandidatesInHistory(normalized)");
    expect(source).not.toContain(
      "magicLinkEnabled ? redactCpfCandidatesInHistory(normalized) : normalized",
    );
    expect(
      source.match(/fetchRedactedLlmPayload\(\s*(?:withEconomyModelFallback\(fetch\)|fetch),/g),
    ).toHaveLength(6);
    expect(source).toContain("const safeMsgs = redactCpfCandidatesInHistory(msgs)");
    expect(source).not.toMatch(
      /fetch\("https:\/\/(?:api\.openai\.com|api\.deepseek\.com|ai\.gateway\.lovable\.dev)\/v1\/chat\/completions"/,
    );
  });
});

// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: {
      slug: "luto-cruzeiro",
      product: { commercialProductCode: "CRUZEIRO_LIFE", releaseChannel: "pilot" },
      branding: { shortName: "Teste", productName: "Gestão de Teste" },
    },
    modules: ["funeral_assistance"],
    loading: false,
    hasModule: () => true,
  }),
}));

const assistance = await import("../src/lib/funeral-assistance");
const { AssistancePage } = await import("../src/pages/AssistancePage");
const { env } = await import("../src/lib/env");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const validForm = {
  ...assistance.emptyOpenRequestForm,
  personId: "00000000-0000-4000-8000-00000000a102",
  subscriptionId: "00000000-0000-4000-8000-00000000a202",
  callerName: "Parente Exemplo",
  callerPhone: "(51) 98888-7777",
  eventDate: "2026-10-18T08:30",
  eventLocation: "Hospital Exemplo",
  benefitCodes: ["FUNERAL_ASSISTANCE", "TRANSFER"],
};

describe("assistência funeral: regras da tela", () => {
  it("reconhece a causa da morte e deixa local e cidade passarem", () => {
    expect(assistance.mentionsCauseOfDeath("Causa da morte: exemplo")).toBe(true);
    expect(assistance.mentionsCauseOfDeath("causa mortis")).toBe(true);
    expect(assistance.mentionsCauseOfDeath("CID-10 X00")).toBe(true);
    expect(assistance.mentionsCauseOfDeath("Hospital Exemplo, quarto 3")).toBe(false);
    expect(assistance.mentionsCauseOfDeath("Cidade Exemplo")).toBe(false);
  });

  it("valida o formulário de abertura em português", () => {
    const now = new Date("2026-10-18T12:00:00").getTime();
    expect(assistance.validateOpenRequest(validForm, now)).toEqual({});
    const errors = assistance.validateOpenRequest(
      {
        ...assistance.emptyOpenRequestForm,
        callerPhone: "123",
        eventDate: "2026-10-25T08:00",
        notes: "Família contou a causa da morte",
      },
      now,
    );
    expect(errors.personId).toBe("Escolha o falecido na busca.");
    expect(errors.callerName).toBe("Informe o nome de quem chamou.");
    expect(errors.callerPhone).toBe("Use DDD e número.");
    expect(errors.eventDate).toBe("A data do óbito não pode estar no futuro.");
    expect(errors.eventLocation).toBe("Informe o local onde a pessoa está.");
    expect(errors.benefitCodes).toBe("Escolha ao menos um benefício.");
    expect(errors.notes).toBe(assistance.CAUSE_OF_DEATH_MESSAGE);
  });

  it("monta o comando de abertura sem campos vazios e sem causa da morte", () => {
    const input = assistance.buildOpenRequestInput("org-1", validForm, "assistencia-chave-1");
    expect(input).toMatchObject({
      organizationId: "org-1",
      personId: validForm.personId,
      subscriptionId: validForm.subscriptionId,
      callerName: "Parente Exemplo",
      callerPhone: "51988887777",
      eventLocation: "Hospital Exemplo",
      benefitCodes: ["FUNERAL_ASSISTANCE", "TRANSFER"],
      idempotencyKey: "assistencia-chave-1",
    });
    expect(input).not.toHaveProperty("notes");
    expect(input).not.toHaveProperty("eventCity");
    expect(Object.keys(input).some((key) => /caus|cid/i.test(key))).toBe(false);
    expect(typeof input.eventDate).toBe("string");
  });

  it("monta o caminho do documento na pasta do atendimento", () => {
    expect(assistance.safeFileName("Certidão de Óbito (1).PDF")).toBe("Certidao-de-Obito-1.pdf");
    expect(assistance.documentObjectPath("org", "req", "certidão.pdf", 5)).toBe(
      "org/req/5-certidao.pdf",
    );
    expect(
      assistance.validateDocumentFile({ name: "a.exe", size: 10, type: "application/x" }),
    ).toBe("Envie PDF, JPG ou PNG.");
    expect(
      assistance.validateDocumentFile({
        name: "a.pdf",
        size: 11 * 1024 * 1024,
        type: "application/pdf",
      }),
    ).toBe("O arquivo pode ter no máximo 10 MB.");
  });

  it("mostra a mensagem do banco em português e esconde erro técnico", () => {
    expect(
      assistance.toAssistanceError(
        { code: "22023", message: "Já existe um atendimento para esta pessoa." },
        "x",
      ).message,
    ).toBe("Já existe um atendimento para esta pessoa.");
    expect(
      assistance.toAssistanceError({ code: "42501", message: "permission denied for table x" }, "x")
        .message,
    ).toBe(assistance.ASSISTANCE_PERMISSION_MESSAGE);
    expect(assistance.toAssistanceError({ code: "PGRST202", message: "x" }, "y").message).toContain(
      "ainda não foram instalados",
    );
  });

  it("lê o detalhe do banco com os motivos por benefício", () => {
    const detail = assistance.mapDetail({
      id: "r1",
      number: "ATE-000001",
      status: "DENIED",
      eligibilityStatus: "DENIED",
      eligibility: { referenceDate: "2026-10-18", overdueTolerancePendingClient: true },
      person: { id: "p1", fullName: "Pessoa Exemplo" },
      subscription: { id: "s1", status: "ACTIVE" },
      caller: { name: "Parente" },
      benefits: [
        {
          id: "b1",
          benefitCode: "TRANSFER",
          benefitName: "Translado",
          status: "DENIED",
          denialCodes: ["WAITING_PERIOD"],
          denialReason:
            "Carência de Translado não cumprida na data do óbito: termina em 01/12/2026.",
        },
      ],
      steps: [{ id: "st1", code: "RECEBER_CHAMADO", name: "Receber o chamado", status: "XYZ" }],
      documents: [],
    });
    expect(detail.benefits[0].denialCodes).toEqual(["WAITING_PERIOD"]);
    expect(detail.benefits[0].denialReason).toContain("Carência de Translado");
    expect(detail.steps[0].status).toBe("PENDING");
    expect(detail.referenceDate).toBe("2026-10-18");
  });
});

describe("assistência funeral: demonstração", () => {
  beforeEach(() => {
    assistance.resetDemoAssistance();
  });

  it("nega o translado em carência, autoriza a exceção, anda as etapas e conclui", async () => {
    expect(env.useMocks).toBe(true);
    const context = await assistance.loadAssistanceContext("luto-cruzeiro");
    expect(context.canAuthorizeException).toBe(true);
    expect(context.steps.every((step) => step.pendingClient)).toBe(true);

    const found = await assistance.searchBeneficiaries(context.organizationId, "joão");
    expect(found).toHaveLength(1);

    const opened = await assistance.openAssistanceRequest(
      assistance.buildOpenRequestInput(
        context.organizationId,
        {
          ...validForm,
          eventDate: new Date(Date.now() - 3_600_000).toISOString(),
        },
        "assistencia-demo-1",
      ),
    );
    expect(opened.status).toBe("DENIED");
    let detail = await assistance.loadAssistanceRequest(opened.id);
    const transfer = detail.benefits.find((item) => item.benefitCode === "TRANSFER");
    expect(transfer?.status).toBe("DENIED");
    expect(transfer?.denialReason).toMatch(/^Carência de Translado não cumprida/);
    expect(detail.benefits.find((item) => item.benefitCode === "FUNERAL_ASSISTANCE")?.status).toBe(
      "ELIGIBLE",
    );

    await expect(
      assistance.openAssistanceRequest(
        assistance.buildOpenRequestInput(context.organizationId, validForm, "assistencia-demo-2"),
      ),
    ).rejects.toThrow("Já existe um atendimento para esta pessoa.");

    await expect(assistance.authorizeException(opened.id, "curta")).rejects.toThrow(
      /justificativa/,
    );
    await assistance.authorizeException(opened.id, "Liberado pela diretoria nesta data.");
    detail = await assistance.loadAssistanceRequest(opened.id);
    expect(detail.status).toBe("AUTHORIZED");
    expect(detail.eligibilityStatus).toBe("EXCEPTION_AUTHORIZED");
    expect(detail.exception?.justification).toBe("Liberado pela diretoria nesta data.");

    await expect(assistance.closeAssistanceRequest(opened.id, "COMPLETED", "")).rejects.toThrow(
      /Faltam 4 etapa/,
    );
    await expect(
      assistance.updateStep({
        requestId: opened.id,
        stepId: detail.steps[0].id,
        status: "DONE",
        providerId: null,
        notes: "CID informado",
      }),
    ).rejects.toThrow(assistance.CAUSE_OF_DEATH_MESSAGE);
    for (const step of detail.steps.filter((item) => item.required)) {
      await assistance.updateStep({
        requestId: opened.id,
        stepId: step.id,
        status: "DONE",
        providerId: null,
        notes: "",
      });
    }
    await assistance.closeAssistanceRequest(opened.id, "COMPLETED", "Serviço realizado.");
    detail = await assistance.loadAssistanceRequest(opened.id);
    expect(detail.status).toBe("COMPLETED");
    await expect(
      assistance.updateStep({
        requestId: opened.id,
        stepId: detail.steps[4].id,
        status: "DONE",
        providerId: null,
        notes: "",
      }),
    ).rejects.toThrow("O atendimento já foi encerrado.");
  });

  it("fatura em atraso nega o direito com o motivo em português", async () => {
    const context = await assistance.loadAssistanceContext("luto-cruzeiro");
    const [ana] = await assistance.searchBeneficiaries(context.organizationId, "Ana");
    const opened = await assistance.openAssistanceRequest(
      assistance.buildOpenRequestInput(
        context.organizationId,
        {
          ...validForm,
          personId: ana.personId,
          subscriptionId: ana.subscriptionId,
          eventDate: new Date(Date.now() - 3_600_000).toISOString(),
          benefitCodes: ["FUNERAL_ASSISTANCE"],
        },
        "assistencia-demo-3",
      ),
    );
    const detail = await assistance.loadAssistanceRequest(opened.id);
    expect(detail.status).toBe("DENIED");
    expect(detail.denialReason).toMatch(/fatura\(s\) em atraso/);
  });
});

describe("tela de assistência funeral", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    assistance.resetDemoAssistance();
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  async function flush() {
    for (let index = 0; index < 6; index += 1) {
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 0));
      });
    }
  }

  it("abre ligada aos comandos, com aviso das regras provisórias e sem campo de causa", async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() =>
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter>
            <AssistancePage funeralOnly />
          </MemoryRouter>
        </QueryClientProvider>,
      ),
    );
    await flush();
    const text = container.textContent ?? "";
    expect(text).toContain("Acionamento do benefício");
    expect(text).toContain("Regras provisórias");
    expect(text).toContain("O procedimento real ainda vai ser enviado pelo cliente");
    expect(text).toContain("Nenhum atendimento aberto");
    expect(text).not.toContain("PRONTO PARA CONECTAR");

    const openButton = Array.from(container.querySelectorAll("button")).find((button) =>
      button.textContent?.includes("Abrir solicitação"),
    );
    act(() => openButton?.click());
    await flush();
    const formText = container.textContent ?? "";
    expect(formText).toContain("Quem chamou");
    expect(formText).toContain("Data e hora do óbito");
    expect(formText).toContain("Não registre a causa da morte");
    expect(formText).not.toMatch(/Causa da morte\s*$/im);
    const labels = Array.from(container.querySelectorAll(".field-label")).map(
      (label) => label.textContent ?? "",
    );
    expect(labels.some((label) => /causa/i.test(label))).toBe(false);
  });
});

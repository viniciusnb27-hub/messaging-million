import { describe, expect, it } from "vitest";
import {
  applyForcedMarker,
  isOfferAcceptance,
  isVendaOfferAcceptance,
  planReceptiveTurn,
  PRONTO_CPF_REQUEST_COPY,
  type ReceptiveTurnFlags,
  type ReceptiveTurnInput,
} from "../../supabase/functions/_shared/receptive-sales-turn";

const ALL_ON: ReceptiveTurnFlags = {
  clinicEnabled: true,
  prontoEnabled: true,
  magicLinkEnabled: true,
};
const at = (message: string, extra: Partial<ReceptiveTurnInput> = {}) =>
  planReceptiveTurn(
    { message, previousAssistant: null, earlierUserMessages: [], messageHasCpf: false, ...extra },
    ALL_ON,
  );

describe("planReceptiveTurn", () => {
  it.each([
    ["Oi", "greeting"],
    ["Bom dia, tudo bem?", "greeting"],
    ["Quanto custa?", "price"],
    ["qual o valor da mensalidade", "price"],
    ["Preciso de pronto atendimento", "care_now"],
    ["pronto atendimento", "care_now"],
    ["quero falar com um médico agora", "care_now"],
    ["minha filha está com febre, tem como consultar?", "care_now"],
    ["consulta agora", "care_now"],
    ["O plano tem pronto atendimento?", "other"],
    ["preciso de uma consulta agora, é grátis?", "care_now"],
    ["quero contratar um plano com consulta", "buy_now"],
    ["Quanto custa a consulta?", "price"],
    ["dor no peito forte", "emergency"],
    ["meu pai desmaiou", "emergency"],
    ["Quero falar com um atendente", "human"],
    ["tem alguém de verdade? quero conversar com uma pessoa", "human"],
    ["achei caro", "objection"],
    ["vou pensar", "objection"],
    ["quero contratar", "buy_now"],
    ["me manda o link", "buy_now"],
    ["quero a consulta grátis", "buy_now"],
    ["como faço pra assinar?", "buy_now"],
    ["Somos 5 pessoas", "sizing"],
    ["tenho uma empresa com 4 funcionários", "sizing"],
    ["empresa com 5 colaboradores", "large_account"],
    ["somos 7 pessoas na família", "large_account"],
    ["sou MEI, é só pra mim", "other"],
  ])("%s -> %s", (message, intent) => {
    expect(at(message).intent).toBe(intent);
  });

  it("transfers only large accounts, in line with decideSalesRoute", () => {
    expect(at("empresa com 12 funcionários")).toMatchObject({
      forcedMarker: "TRANSFER_LEAD",
      transferReason: "empresa_5_ou_mais_vidas",
      leadFields: { tipo_cliente: "empresa", vidas: "12" },
    });
    expect(at("minha família, somos 6")).toMatchObject({
      forcedMarker: "TRANSFER_LEAD",
      transferReason: "familia_acima_do_portal",
    });
    expect(at("eu e mais 4", { earlierUserMessages: ["é pra família"] }).forcedMarker).toBeNull();
    expect(at("eu e mais 4", { earlierUserMessages: ["é pra família"] }).leadFields.vidas).toBe(
      "5",
    );
  });

  it("reads the number of lives across turns", () => {
    const plan = at("8", {
      previousAssistant: "Legal! Quantas vidas seriam?",
      earlierUserMessages: ["É para a minha empresa"],
    });
    expect(plan.intent).toBe("large_account");
    expect(at("8").intent).toBe("other");
  });

  it("forces the CPF check only after the system asked for it or after a care request", () => {
    expect(
      at("123.456.789-09", { messageHasCpf: true, previousAssistant: PRONTO_CPF_REQUEST_COPY }),
    ).toMatchObject({ intent: "care_cpf", forcedMarker: "SEND_MAGIC_LINK" });
    expect(
      at("123.456.789-09", {
        messageHasCpf: true,
        earlierUserMessages: ["preciso de pronto atendimento"],
      }).intent,
    ).toBe("care_cpf");
    expect(at("meu cpf 123.456.789-09", { messageHasCpf: true })).toMatchObject({
      intent: "cpf_unsolicited",
      forcedMarker: "OPEN_EVA_PATIENT_REGISTRATION",
      leadFields: {},
    });
  });

  it("sends a non-patient to the portal after the CPF request", () => {
    expect(at("não sou paciente", { previousAssistant: PRONTO_CPF_REQUEST_COPY })).toMatchObject({
      intent: "no_registration",
      forcedMarker: "OPEN_EVA_PATIENT_REGISTRATION",
    });
  });

  it("accepts a short yes only after a link or free consultation offer", () => {
    expect(
      at("sim", { previousAssistant: "Quer fazer a primeira consulta grátis pelo portal?" }).intent,
    ).toBe("buy_now");
    expect(at("sim", { previousAssistant: "É só para você?" }).intent).toBe("other");
  });

  it("falls back to the portal when the video check is off, and to nothing without the portal", () => {
    const off = { clinicEnabled: true, prontoEnabled: true, magicLinkEnabled: false };
    const input = {
      message: "preciso de um médico agora",
      previousAssistant: null,
      earlierUserMessages: [],
      messageHasCpf: false,
    };
    expect(planReceptiveTurn(input, off).forcedMarker).toBe("OPEN_EVA_PATIENT_REGISTRATION");
    expect(planReceptiveTurn(input, { ...off, clinicEnabled: false }).forcedMarker).toBeNull();
  });

  it("strips the audio transcription marker before reading the message", () => {
    expect(at("[Áudio transcrito] quanto custa?").intent).toBe("price");
  });
});

describe("applyForcedMarker", () => {
  it("keeps a response that already has the marker", () => {
    expect(applyForcedMarker("Claro!\nSEND_MAGIC_LINK", "SEND_MAGIC_LINK")).toBe(
      "Claro!\nSEND_MAGIC_LINK",
    );
  });
  it("replaces sales prose that lacks the marker", () => {
    expect(applyForcedMarker("Para quem é o plano?", "SEND_MAGIC_LINK")).toBe("SEND_MAGIC_LINK");
    expect(applyForcedMarker("Me passa seu CPF?", "OPEN_EVA_PATIENT_REGISTRATION")).toBe(
      "OPEN_EVA_PATIENT_REGISTRATION",
    );
  });
  it("appends a transfer and leaves other turns alone", () => {
    expect(applyForcedMarker("Vou chamar a equipe.", "TRANSFER_LEAD")).toBe(
      "Vou chamar a equipe.\nTRANSFER_LEAD",
    );
    expect(applyForcedMarker("Oi!", null)).toBe("Oi!");
  });
});

describe("aceite de oferta", () => {
  it("fora da venda autônoma, sim a uma pergunta sobre cadastro não é aceite de link", () => {
    expect(isOfferAcceptance("sim", "Você já fez seu cadastro?")).toBe(false);
    expect(isOfferAcceptance("sim", "Quer que eu mande o link?")).toBe(true);
  });

  it("na venda autônoma, sim à oferta de cadastro ou PIX no chat vale como aceite", () => {
    expect(isVendaOfferAcceptance("sim", "Faço seu cadastro e o PIX aqui no chat?")).toBe(true);
    expect(isVendaOfferAcceptance("talvez", "Faço seu cadastro aqui no chat?")).toBe(false);
  });
});

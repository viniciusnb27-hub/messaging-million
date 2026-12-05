import { describe, expect, it } from "vitest";
import {
  NFSE_CERT_MAX_BYTES,
  bpsToPercentText,
  bytesToBase64,
  describeCertificate,
  formatAccessKey,
  isValidNationalSeries,
  normalizeNfseCertificateStatus,
  validateCertificateUpload,
  missingSettings,
  normalizeNfseOverview,
  percentTextToBps,
  settingsToPayload,
} from "@/lib/eva/nfse";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";

describe("tela de notas fiscais: modelo", () => {
  it("lê uma resposta vazia ou torta sem quebrar", () => {
    for (const raw of [null, undefined, [], {}, "x", { invoices: "x", settings: 3 }]) {
      const model = normalizeNfseOverview(raw);
      expect(model.invoices).toEqual([]);
      expect(model.flagEnabled).toBe(false);
      expect(model.summary.emitida).toBe(0);
      expect(model.settings.ambiente).toBe("HOMOLOGACAO");
    }
  });

  it("descarta nota com status desconhecido e converte a configuração", () => {
    const model = normalizeNfseOverview({
      flagEnabled: true,
      canManage: true,
      settings: { aliquota_iss_bps: 350, ambiente: "PRODUCAO", cnpj_prestador: "12345678000195" },
      invoices: [
        { id: "a", status: "EMITIDA", amountCents: 3990, hasPdf: true },
        { id: "b", status: "OUTRO" },
        { status: "ERRO" },
      ],
    });
    expect(model.invoices.map((item) => item.id)).toEqual(["a"]);
    expect(model.invoices[0].hasPdf).toBe(true);
    expect(model.settings.aliquotaIss).toBe("3,5");
    expect(model.settings.ambiente).toBe("PRODUCAO");
    expect(model.flagEnabled).toBe(true);
  });

  it("converte alíquota entre texto e pontos-base", () => {
    expect(percentTextToBps("3")).toBe(300);
    expect(percentTextToBps("3,5%")).toBe(350);
    expect(percentTextToBps("")).toBeNull();
    expect(percentTextToBps("abc")).toBeNull();
    expect(bpsToPercentText(300)).toBe("3");
    expect(bpsToPercentText(null)).toBe("");
  });

  it("lista o que falta e monta o corpo de salvar", () => {
    const empty = normalizeNfseOverview({}).settings;
    expect(missingSettings(empty)).toContain("CNPJ do prestador");
    const full = {
      ...empty,
      cnpjPrestador: "12.345.678/0001-95",
      inscricaoMunicipal: "123",
      itemListaServico: "040101",
      codigoCnae: "8630-5/04",
      municipioPrestacaoIbge: "4106902",
      aliquotaIss: "3",
      regimeTributario: "SIMPLES_NACIONAL",
      emitFrom: "2026-11-01",
    };
    expect(missingSettings(full)).toEqual([]);
    expect(settingsToPayload(full)).toMatchObject({ aliquotaIssBps: 300, emitFrom: "2026-11-01" });
  });

  it("a rota existe no Financeiro e o atalho está no hub da Diretoria", () => {
    const module = EVA_V11_MODULES.find((item) => item.key === "finance.nfse");
    expect(module?.path).toBe("/financeiro/notas-fiscais");
    expect(module?.group).toBe("Financeiro");
    const hrefs = C_LEVEL_SPACES.flatMap((space) => space.items.map((item) => item.href));
    expect(hrefs).toContain("/financeiro/notas-fiscais");
  });
});

describe("tela de notas fiscais: Emissor Nacional", () => {
  const base = normalizeNfseOverview({}).settings;
  const full = {
    ...base,
    cnpjPrestador: "12345678000195",
    inscricaoMunicipal: "123",
    itemListaServico: "040101",
    codigoCnae: "8630504",
    municipioPrestacaoIbge: "4106902",
    aliquotaIss: "3",
    regimeTributario: "SIMPLES_NACIONAL",
    emitFrom: "2026-11-01",
  };

  it("provedor padrão é BrasilNFe e o Emissor Nacional é lido", () => {
    expect(base.provider).toBe("BRASILNFE");
    const model = normalizeNfseOverview({
      settings: {
        provider: "EMISSOR_NACIONAL",
        codigo_tributacao_nacional: "040101",
        codigo_nbs: "123012200",
      },
      invoices: [
        { id: "a", status: "EMITIDA", accessKey: "1".repeat(50) },
        { id: "b", status: "ERRO" },
      ],
    });
    expect(model.settings.provider).toBe("EMISSOR_NACIONAL");
    expect(model.settings.codigoNbs).toBe("123012200");
    expect(model.invoices[0].accessKey).toBe("1".repeat(50));
    expect(model.invoices[1].accessKey).toBeNull();
  });

  it("BrasilNFe não exige os campos novos; Emissor Nacional exige", () => {
    expect(missingSettings(full)).toEqual([]);
    const nacional = { ...full, provider: "EMISSOR_NACIONAL" as const, serieRps: "A" };
    expect(missingSettings(nacional)).toEqual([
      "Série (só números)",
      "Código de tributação nacional (6 números)",
      "NBS (9 números)",
    ]);
    expect(
      missingSettings({
        ...nacional,
        serieRps: "1",
        codigoTributacaoNacional: "040101",
        codigoNbs: "123012200",
      }),
    ).toEqual([]);
    expect(
      missingSettings({
        ...nacional,
        serieRps: "1",
        codigoTributacaoNacional: "0401",
        codigoNbs: "12301220",
      }),
    ).toHaveLength(2);
  });

  it("série nacional aceita só 1 a 5 números", () => {
    for (const ok of ["1", "00001", "12345"]) expect(isValidNationalSeries(ok)).toBe(true);
    for (const bad of ["", "A", "1A", "123456", "1 2"])
      expect(isValidNationalSeries(bad)).toBe(false);
  });

  it("o corpo de salvar leva provedor e códigos (vazio vira null)", () => {
    expect(
      settingsToPayload({ ...full, provider: "EMISSOR_NACIONAL", codigoNbs: "123.012.200" }),
    ).toMatchObject({
      provider: "EMISSOR_NACIONAL",
      codigoNbs: "123012200",
      codigoTributacaoNacional: null,
    });
  });

  it("formata a chave de acesso em blocos de 4", () => {
    expect(formatAccessKey(null)).toBeNull();
    expect(formatAccessKey("1".repeat(50))).toBe(Array(12).fill("1111").join(" ") + " 11");
    expect(formatAccessKey("abc")).toBe("abc");
  });

  it("status do certificado: nenhum, aguardando leitura, ok, vence logo, vencido", () => {
    const now = new Date("2026-11-08T12:00:00Z");
    const st = (extra: Record<string, unknown>) =>
      normalizeNfseCertificateStatus({ configured: true, ...extra });
    expect(describeCertificate(normalizeNfseCertificateStatus(null), now)).toEqual({
      kind: "none",
    });
    expect(describeCertificate(st({ subject: "", expiresAt: null }), now)).toEqual({
      kind: "waiting",
    });
    expect(
      describeCertificate(st({ subject: "EMPRESA:123", expiresAt: "2027-06-01T00:00:00Z" }), now)
        .kind,
    ).toBe("ok");
    const soon = describeCertificate(
      st({ subject: "EMPRESA:123", expiresAt: "2026-11-30T00:00:00Z" }),
      now,
    );
    expect(soon).toMatchObject({ kind: "expiring", daysLeft: 21 });
    expect(
      describeCertificate(st({ subject: "EMPRESA:123", expiresAt: "2026-12-08T11:00:00Z" }), now)
        .kind,
    ).toBe("expiring");
    expect(
      describeCertificate(st({ subject: "EMPRESA:123", expiresAt: "2026-12-09T00:00:00Z" }), now)
        .kind,
    ).toBe("ok");
    expect(
      describeCertificate(st({ subject: "EMPRESA:123", expiresAt: "2026-11-01T00:00:00Z" }), now)
        .kind,
    ).toBe("expired");
  });

  it("valida o envio do certificado antes de chamar o banco", () => {
    const file = { name: "cert.pfx", size: 4000 };
    expect(validateCertificateUpload(null, "x")).toMatch(/Escolha/);
    expect(validateCertificateUpload({ name: "cert.pem", size: 10 }, "x")).toMatch(/\.pfx/);
    expect(validateCertificateUpload({ name: "a.pfx", size: 0 }, "x")).toMatch(/vazio/);
    expect(
      validateCertificateUpload({ name: "a.P12", size: NFSE_CERT_MAX_BYTES + 1 }, "x"),
    ).toMatch(/grande/);
    expect(validateCertificateUpload(file, "")).toMatch(/senha/);
    expect(validateCertificateUpload(file, "segredo")).toBeNull();
    expect(validateCertificateUpload({ name: "a.P12", size: NFSE_CERT_MAX_BYTES }, "s")).toBeNull();
  });

  it("converte bytes em base64", () => {
    expect(bytesToBase64(new Uint8Array([72, 105]))).toBe("SGk=");
    expect(bytesToBase64(new Uint8Array(100_000).fill(65)).length).toBe(133_336);
  });
});

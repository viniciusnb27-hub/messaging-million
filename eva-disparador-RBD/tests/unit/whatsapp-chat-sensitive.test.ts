import { describe, expect, it } from "vitest";
import {
  classifySensitiveInbound,
  isValidCpf,
  SENSITIVE_PLACEHOLDERS,
} from "../../supabase/functions/_shared/whatsapp-chat-sensitive";
import { expectedSensitiveKind } from "../../supabase/functions/_shared/whatsapp-chat-registration";

const CPF = "529.982.247-25";
const CPF_DIGITS = "52998224725";

describe("MobiMedical pelo WhatsApp: dado sensível sai do texto antes de gravar", () => {
  it("CPF válido sai do texto em qualquer passo, com pontos, traços ou espaços", () => {
    for (const text of [CPF, CPF_DIGITS, "meu cpf é 529 982 247 25 ok", `CPF: ${CPF}.`]) {
      const result = classifySensitiveInbound(text, null);
      expect(result.content).not.toMatch(/\d{3}/);
      expect(result.content).toContain(SENSITIVE_PLACEHOLDERS.CPF);
      expect(result.sealed).toEqual({ kind: "CPF", value: CPF_DIGITS });
    }
  });

  it("telefone de 11 dígitos fora do passo do CPF continua no texto", () => {
    const result = classifySensitiveInbound("me liga no 41999990001", null);
    expect(result).toEqual({ content: "me liga no 41999990001", sealed: null, redacted: false });
  });

  it("no passo do CPF até um CPF com dígito errado é tirado (e lacrado para a conferência)", () => {
    const result = classifySensitiveInbound("529.982.247-26", "CPF");
    expect(result.content).toBe(SENSITIVE_PLACEHOLDERS.CPF);
    expect(result.sealed).toEqual({ kind: "CPF", value: "52998224726" });
    const short = classifySensitiveInbound("5299822472", "CPF");
    expect(short.content).toBe(SENSITIVE_PLACEHOLDERS.CPF);
  });

  it("PIN só é PIN no passo do PIN; qualquer número digitado ali sai do texto", () => {
    expect(classifySensitiveInbound("4821", "PIN")).toEqual({
      content: SENSITIVE_PLACEHOLDERS.PIN,
      sealed: { kind: "PIN", value: "4821" },
      redacted: true,
    });
    expect(classifySensitiveInbound("meu pin é 4 8 2 1", "PIN").sealed).toEqual({
      kind: "PIN",
      value: "4821",
    });
    expect(classifySensitiveInbound("482", "PIN").content).toBe(SENSITIVE_PLACEHOLDERS.PIN);
    expect(classifySensitiveInbound("48217", "PIN").content).toBe(SENSITIVE_PLACEHOLDERS.PIN);
    expect(classifySensitiveInbound("4821", null).content).toBe("4821");
  });

  it("data de nascimento só no passo dela, em vários formatos", () => {
    for (const [text, value] of [
      ["25/03/1985", "25/03/1985"],
      ["nasci em 5-3-1985", "05/03/1985"],
      ["25031985", "25/03/1985"],
      ["25.03.85", "25/03/1985"],
    ]) {
      const result = classifySensitiveInbound(text, "BIRTH_DATE");
      expect(result.content).not.toMatch(/\d/);
      expect(result.sealed).toEqual({ kind: "BIRTH_DATE", value });
    }
    expect(classifySensitiveInbound("consulta dia 25/03/2026?", null).content).toBe(
      "consulta dia 25/03/2026?",
    );
  });

  it("código de 6 números no passo do código", () => {
    expect(classifySensitiveInbound("123456", "OTP")).toEqual({
      content: SENSITIVE_PLACEHOLDERS.OTP,
      sealed: { kind: "OTP", value: "123456" },
      redacted: true,
    });
  });

  it("cada passo diz qual dado espera", () => {
    expect(expectedSensitiveKind("ASK_CPF")).toBe("CPF");
    expect(expectedSensitiveKind("DEP_CPF")).toBe("CPF");
    expect(expectedSensitiveKind("ASK_BIRTH_DATE")).toBe("BIRTH_DATE");
    expect(expectedSensitiveKind("PIN_CREATE")).toBe("PIN");
    expect(expectedSensitiveKind("PIN_VERIFY")).toBe("PIN");
    expect(expectedSensitiveKind("OTP_VERIFY")).toBe("OTP");
    expect(expectedSensitiveKind("PLAN_CHOOSE")).toBeNull();
    expect(expectedSensitiveKind(null)).toBeNull();
  });

  it("dígitos verificadores do CPF", () => {
    expect(isValidCpf(CPF)).toBe(true);
    expect(isValidCpf("111.111.111-11")).toBe(false);
    expect(isValidCpf("52998224726")).toBe(false);
  });
});

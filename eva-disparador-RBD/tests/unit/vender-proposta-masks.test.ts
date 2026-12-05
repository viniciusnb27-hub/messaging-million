import { describe, expect, it, vi } from "vitest";
import {
  formatCep,
  formatCnpj,
  formatCpf,
  formatPhoneBr,
  isValidCep,
  isValidCnpj,
  isValidCpf,
  isValidPhoneBr,
  normalizeDocument,
} from "@/lib/eva/vender/masks";
import { lookupCep, lookupCnpj } from "@/lib/eva/vender/public-data";

const json = (body: unknown, ok = true) => ({ ok, json: async () => body }) as unknown as Response;

describe("máscaras e dígitos", () => {
  it("valida CPF pelo dígito", () => {
    expect(isValidCpf("529.982.247-25")).toBe(true);
    expect(isValidCpf("52998224726")).toBe(false);
    expect(isValidCpf("111.111.111-11")).toBe(false);
    expect(isValidCpf("123")).toBe(false);
  });

  it("valida CNPJ numérico e alfanumérico pelo dígito", () => {
    expect(isValidCnpj("11.222.333/0001-81")).toBe(true);
    expect(isValidCnpj("11222333000182")).toBe(false);
    expect(isValidCnpj("12.ABC.345/01DE-35")).toBe(true);
    expect(isValidCnpj("12abc34501de35")).toBe(true);
    expect(isValidCnpj("12ABC34501DE34")).toBe(false);
    expect(isValidCnpj("00000000000000")).toBe(false);
  });

  it("aplica máscara e guarda sem máscara", () => {
    expect(formatCpf("52998224725")).toBe("529.982.247-25");
    expect(formatCnpj("12abc34501de35")).toBe("12.ABC.345/01DE-35");
    expect(formatPhoneBr("5541999990000")).toBe("(41) 99999-0000");
    expect(formatPhoneBr("4132221111")).toBe("(41) 3222-1111");
    expect(formatCep("80010000")).toBe("80010-000");
    expect(normalizeDocument("529.982.247-25", "PERSON")).toBe("52998224725");
    expect(normalizeDocument("12.abc.345/01de-35", "COMPANY")).toBe("12ABC34501DE35");
  });

  it("valida telefone e CEP", () => {
    expect(isValidPhoneBr("(41) 99999-0000")).toBe(true);
    expect(isValidPhoneBr("(41) 3222-1111")).toBe(true);
    expect(isValidPhoneBr("(41) 89999-0000")).toBe(false);
    expect(isValidPhoneBr("12345")).toBe(false);
    expect(isValidCep("80010-000")).toBe(true);
    expect(isValidCep("1234")).toBe(false);
  });
});

describe("consulta pública", () => {
  it("não consulta CNPJ com dígito errado nem alfanumérico", async () => {
    const fetchImpl = vi.fn();
    expect(await lookupCnpj("11222333000182", fetchImpl)).toBeNull();
    expect(await lookupCnpj("12ABC34501DE35", fetchImpl)).toBeNull();
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("consulta CNPJ válido mandando só o número", async () => {
    const fetchImpl = vi.fn(async () =>
      json({
        razao_social: "Padaria Pão Quente LTDA",
        municipio: "Araucária",
        uf: "pr",
        cep: "83700000",
      }),
    );
    const info = await lookupCnpj("11.222.333/0001-81", fetchImpl);
    expect(info).toEqual({
      legalName: "Padaria Pão Quente LTDA",
      city: "Araucária",
      state: "PR",
      postalCode: "83700000",
    });
    expect(fetchImpl.mock.calls[0]?.[0]).toBe(
      "https://brasilapi.com.br/api/cnpj/v1/11222333000181",
    );
  });

  it("falha de rede devolve nulo, sem lançar", async () => {
    const fetchImpl = vi.fn(async () => {
      throw new Error("bloqueado");
    });
    expect(await lookupCnpj("11222333000181", fetchImpl)).toBeNull();
    expect(await lookupCep("80010000", fetchImpl)).toBeNull();
  });

  it("CEP cai para o ViaCEP quando a BrasilAPI não acha", async () => {
    const fetchImpl = vi.fn(async (url: string) =>
      url.includes("brasilapi")
        ? json({}, false)
        : json({ localidade: "Curitiba", uf: "PR", logradouro: "Rua XV" }),
    );
    expect(await lookupCep("80010-000", fetchImpl)).toEqual({
      city: "Curitiba",
      state: "PR",
      street: "Rua XV",
    });
    expect(await lookupCep("123", fetchImpl)).toBeNull();
  });
});

import { describe, expect, it } from "vitest";
import {
  checarDominio,
  classificarErro,
  comConcorrencia,
  extrairDominio,
  // @ts-expect-error módulo .mjs sem tipos
} from "../../deploy/infrastructure/llm-node/lead-data-api/eva-email-dominio-job.mjs";

describe("extrairDominio", () => {
  it("pega o domínio em minúsculas", () => {
    expect(extrairDominio("Fulano@Empresa.COM.br")).toBe("empresa.com.br");
    expect(extrairDominio("  a@b.com ")).toBe("b.com");
    expect(extrairDominio("x@y.com.")).toBe("y.com");
  });
  it("rejeita o que não é domínio consultável", () => {
    for (const ruim of [
      "",
      "semarroba.com",
      "@x.com",
      "a@",
      "a@localhost",
      "a@1.2.3.4",
      "a@-x.com",
      "a@x..com",
      null,
      5,
    ]) {
      expect(extrairDominio(ruim as never)).toBeNull();
    }
  });
});

describe("classificarErro", () => {
  it("NXDOMAIN e sem dados são definitivos", () => {
    expect(classificarErro({ code: "ENOTFOUND" })).toEqual({
      tipo: "definitivo",
      erro: "nxdomain",
    });
    expect(classificarErro({ code: "ENODATA" })).toEqual({ tipo: "definitivo", erro: "sem_mx" });
  });
  it("erro de rede/servidor é temporário", () => {
    for (const code of ["ETIMEOUT", "ESERVFAIL", "ECONNREFUSED", "EAI_AGAIN"]) {
      expect(classificarErro({ code }).tipo).toBe("temporario");
    }
  });
  it("código desconhecido nunca invalida", () => {
    expect(classificarErro({ code: "EXYZ" }).tipo).toBe("temporario");
    expect(classificarErro(new Error("x")).tipo).toBe("temporario");
  });
});

describe("checarDominio", () => {
  it("tem MX", async () => {
    const r = await checarDominio("a.com", {
      resolver: async () => [{ exchange: "mx.a.com", priority: 10 }],
    });
    expect(r).toMatchObject({ temMx: true, definitivo: true });
  });
  it("MX nulo conta como sem MX", async () => {
    const r = await checarDominio("a.com", {
      resolver: async () => [{ exchange: ".", priority: 0 }],
    });
    expect(r).toMatchObject({ temMx: false, erro: "mx_nulo", definitivo: true });
  });
  it("ENOTFOUND vira sem MX definitivo", async () => {
    const r = await checarDominio("a.com", {
      resolver: async () => {
        throw Object.assign(new Error("x"), { code: "ENOTFOUND" });
      },
    });
    expect(r).toMatchObject({ temMx: false, definitivo: true });
  });
  it("timeout é temporário e não marca inválido", async () => {
    const r = await checarDominio("a.com", {
      resolver: () => new Promise(() => undefined),
      timeoutMs: 10,
    });
    expect(r).toMatchObject({ temMx: null, erro: "timeout", definitivo: false });
  });
});

describe("comConcorrencia", () => {
  it("respeita o limite e mantém a ordem", async () => {
    let ativos = 0;
    let pico = 0;
    const out = await comConcorrencia([1, 2, 3, 4, 5, 6], 2, async (n: number) => {
      ativos++;
      pico = Math.max(pico, ativos);
      await new Promise((r) => setTimeout(r, 5));
      ativos--;
      return n * 2;
    });
    expect(out).toEqual([2, 4, 6, 8, 10, 12]);
    expect(pico).toBeLessThanOrEqual(2);
  });
});

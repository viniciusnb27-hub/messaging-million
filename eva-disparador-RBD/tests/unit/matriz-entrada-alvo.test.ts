// Matriz de entrada: o seletor de alvo recusa qualquer endereço que não seja o do modo pedido.
// Produção só aceita o smoke sem login, homologação só aceita os hosts -homolog, e o modo ci só roda
// em loopback. IDs [SMK-9x] do relatório da frente 11.
import { describe, expect, it } from "vitest";
import { resolverAlvo } from "../e2e/matriz/alvo";

const env = (e: Record<string, string>) => e as unknown as NodeJS.ProcessEnv;

describe("[SMK-9x] Seletor de alvo da matriz de entrada", () => {
  it("[SMK-90] sem variável nenhuma, roda em loopback no modo ci", () => {
    expect(resolverAlvo(env({}))).toEqual({ modo: "ci", baseUrl: "http://127.0.0.1:3101" });
  });

  it("[SMK-91] produção só aceita crm e paciente de produção", () => {
    expect(
      resolverAlvo(
        env({
          EVA_MATRIZ_ALVO: "producao",
          EVA_MATRIZ_BASE_URL: "https://crm.yattatecnologia.com",
        }),
      ).modo,
    ).toBe("producao");
    for (const url of [
      "http://127.0.0.1:3101",
      "https://crm-homolog.yattatecnologia.com",
      "https://example.com",
    ])
      expect(() =>
        resolverAlvo(env({ EVA_MATRIZ_ALVO: "producao", EVA_MATRIZ_BASE_URL: url })),
      ).toThrow("MATRIZ_ALVO_RECUSADO");
  });

  it("[SMK-92] homologação só aceita os hosts de homologação e o projeto tvgxoxlpdpwxbndlncdy", () => {
    const base = {
      EVA_MATRIZ_ALVO: "homolog",
      EVA_MATRIZ_BASE_URL: "https://crm-homolog.yattatecnologia.com",
    };
    expect(resolverAlvo(env(base)).modo).toBe("homolog");
    expect(
      resolverAlvo(
        env({ ...base, EVA_MATRIZ_SUPABASE_URL: "https://tvgxoxlpdpwxbndlncdy.supabase.co" }),
      ).modo,
    ).toBe("homolog");
    expect(() =>
      resolverAlvo(
        env({ ...base, EVA_MATRIZ_SUPABASE_URL: "https://cuzhggjtfamlhdvbzafj.supabase.co" }),
      ),
    ).toThrow("MATRIZ_ALVO_RECUSADO");
    expect(() =>
      resolverAlvo(
        env({ EVA_MATRIZ_ALVO: "homolog", EVA_MATRIZ_BASE_URL: "https://crm.yattatecnologia.com" }),
      ),
    ).toThrow("MATRIZ_ALVO_RECUSADO");
  });

  it("[SMK-93] o modo ci nunca aponta para produção nem para homologação", () => {
    for (const url of [
      "https://crm.yattatecnologia.com",
      "https://paciente-homolog.yattatecnologia.com",
    ])
      expect(() => resolverAlvo(env({ EVA_MATRIZ_BASE_URL: url }))).toThrow("MATRIZ_ALVO_RECUSADO");
  });
});

import { describe, expect, it } from "vitest";
// @ts-expect-error módulo .mjs sem tipos
import {
  acharTermos,
  foraDaAllowlist,
  varrerFonte,
  varrerRepo,
} from "../../scripts/qualidade/varredura-jargao.mjs";
// @ts-expect-error módulo .mjs sem tipos
import {
  limparTitulo,
  lerCommits,
  montarMarkdown,
} from "../../scripts/qualidade/manual-o-que-mudou.mjs";
// @ts-expect-error módulo .mjs sem tipos
import { resumir, montarRelatorio } from "../../scripts/qualidade/e2e-noturno.mjs";

describe("varredura de jargão", () => {
  it("acha os termos proibidos e ignora o resto", () => {
    expect(acharTermos("Saúde do provider")).toEqual(["provider"]);
    expect(acharTermos("Status COMPLETED")).toEqual(["COMPLETED"]);
    expect(acharTermos("Autenticação do paciente")).toEqual([]);
  });

  it("olha texto de tela, não código", () => {
    const fonte = [
      "const provider = 1; // runbook",
      'export const x = <div title="Canário ativo">Postura de voz {provider}</div>;',
      'const o = { label: "agent_key", other: "provider" };',
    ].join("\n");
    const termos = varrerFonte("a.tsx", fonte)
      .map((a: { termo: string }) => a.termo)
      .sort();
    expect(termos).toEqual(["agent_key", "canário", "postura"]);
  });

  it("allowlist aceita o termo por arquivo", () => {
    const achados = [{ arquivo: "a.tsx", linha: 1, termo: "provider", trecho: "" }];
    expect(foraDaAllowlist(achados, { "a.tsx": ["provider"] })).toEqual([]);
    expect(foraDaAllowlist(achados, {})).toHaveLength(1);
  });

  it("nenhuma tela mostra jargão ou inglês proibido (falha se aparecer)", () => {
    const novos = foraDaAllowlist(varrerRepo(), {});
    expect(novos).toEqual([]);
  });
});

describe("o que mudou no Manual", () => {
  it("limpa prefixo de trem e número de PR", () => {
    expect(limparTitulo("Trem 24 (eva_trem_24_20261026): incorpora x (#885)")).toEqual({
      trem: "24",
      texto: "incorpora x",
    });
    expect(limparTitulo("Telas: Chips em cartões")).toEqual({
      trem: null,
      texto: "Chips em cartões",
    });
  });

  it("usa o título do corpo do merge e agrupa por trem sem repetir PR", () => {
    const reg = (h: string, s: string, b: string) =>
      [h + "0".repeat(8), "2026-10-26", s, b].join("\x1f");
    const bruto = [
      reg(
        "a",
        "Merge pull request #874 from x/release/eva-trem-24",
        "Trem 24 (eva_trem_24): correções de telas",
      ),
      reg("b", "Merge branch main", ""),
      reg("c", "Telas: Menu simples (#900)", ""),
    ].join("\x1e");
    const md = montarMarkdown(lerCommits(bruto), { desde: "7.days", ate: "HEAD" });
    expect(md).toContain("## Trem 24");
    expect(md).toContain("correções de telas (PR 874)");
    expect(md).toContain("Menu simples (PR 900)");
    expect(md).not.toContain("Merge branch");
  });
});

describe("e2e noturno", () => {
  it("resume o JSON do Playwright e destaca falhas", () => {
    const json = {
      suites: [
        {
          title: "a.spec.ts",
          file: "a.spec.ts",
          specs: [
            {
              title: "abre",
              tests: [
                {
                  projectName: "mobile-chromium",
                  status: "expected",
                  results: [{ status: "passed" }],
                },
              ],
            },
            {
              title: "quebra",
              tests: [
                {
                  projectName: "desktop-chromium",
                  status: "unexpected",
                  results: [{ status: "failed", error: { message: "boom\nmais" } }],
                },
              ],
            },
          ],
        },
      ],
    };
    const r = resumir(json);
    expect(r.total).toBe(2);
    expect(r.falhas).toHaveLength(1);
    expect(montarRelatorio(r, "2026-10-27", 5000)).toContain("1 falha(s)");
  });
});

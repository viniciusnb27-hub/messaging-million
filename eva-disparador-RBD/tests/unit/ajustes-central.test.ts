import { describe, expect, it } from "vitest";
import { AJUSTES_GROUPS, ajustesHrefs, nfseChecklist } from "@/lib/eva/ajustes-central";
import { normalizeNfseOverview } from "@/lib/eva/nfse";

describe("Central de Ajustes", () => {
  it("tem os 8 grupos na ordem combinada", () => {
    expect(AJUSTES_GROUPS.map((g) => g.label)).toEqual([
      "Empresa e fiscal",
      "Equipe e acessos",
      "Comercial",
      "Financeiro",
      "Produtos",
      "EVA e agentes",
      "Integrações",
      "Sistema",
    ]);
  });

  it("toda linha tem href interno e chaves únicas", () => {
    const hrefs = ajustesHrefs();
    expect(hrefs.length).toBeGreaterThan(8);
    expect(hrefs.every((h) => h.startsWith("/"))).toBe(true);
    const keys = AJUSTES_GROUPS.flatMap((g) => g.rows.map((r) => r.key));
    expect(new Set(keys).size).toBe(keys.length);
    expect(hrefs).toContain("/integracoes");
    expect(hrefs).toContain("/financeiro/fechamento");
  });

  it("checklist da NFS-e aponta o que falta", () => {
    const items = nfseChecklist(normalizeNfseOverview({}));
    expect(items.filter((i) => !i.ok).length).toBe(3);
  });
});

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";
import {
  CONSULTATION_PRICE_RULES,
  createSpecialtiesCache,
  formatConsultationPriceList,
  normalizeDoctors,
  normalizeSlots,
  normalizeSpecialties,
  specialtyLabel,
} from "../../supabase/functions/_shared/clinic-catalog.ts";

const root = join(__dirname, "..", "..");

// Termos que só aparecem juntos quando alguém escreve uma lista de especialidades.
const SPECIALTY_TERMS: Array<[string, RegExp]> = [
  ["cardiologia", /cardiolog/i],
  ["dermatologia", /dermatolog/i],
  ["pediatria", /pediatr/i],
  ["ginecologia", /ginecolog/i],
  ["psiquiatria", /psiquiatr/i],
  ["ortopedia", /ortoped/i],
  ["endocrinologia", /endocrin/i],
  ["neurologia", /neurolog/i],
  ["urologia", /urolog/i],
  ["oftalmologia", /oftalmolog/i],
  ["otorrino", /otorrino/i],
  ["gastro", /gastroenter/i],
  ["geriatria", /geriatr/i],
  ["reumatologia", /reumatolog/i],
  ["pneumologia", /pneumolog/i],
  ["clinica geral", /cl[ií]nic[oa]\s+geral/i],
  ["psicologia", /psic[oó]log/i],
  ["nutricao", /nutri[cç][aã]o|nutricionista/i],
];

const SCAN_DIRS = ["src", "supabase/functions", "public"];
const EXTENSIONS = /\.(ts|tsx|js|mjs|cjs|json)$/;
// Únicos arquivos que podem citar especialidades em sequência: textos gerados
// e tipos do banco (não são listas de opções).
const ALLOWED = new Set([
  "src/integrations/supabase/types.ts",
  "supabase/functions/_shared/eden-vendedora.generated.ts",
]);

function files(dir: string): string[] {
  const out: string[] = [];
  let entries: string[] = [];
  try {
    entries = readdirSync(dir);
  } catch {
    return out;
  }
  for (const entry of entries) {
    if (entry === "node_modules" || entry.startsWith(".")) continue;
    const full = join(dir, entry);
    const stat = statSync(full);
    if (stat.isDirectory()) out.push(...files(full));
    else if (EXTENSIONS.test(entry)) out.push(full);
  }
  return out;
}

function fixedListsIn(text: string): string[] {
  const found: string[] = [];
  // Um array literal (sem colchetes aninhados) com 2+ textos que SÃO nomes de
  // especialidade (o texto começa pelo nome), de especialidades diferentes.
  for (const match of text.matchAll(/\[[^[\]]{0,800}\]/g)) {
    const literals = [...match[0].matchAll(/["'`]([^"'`\n]{2,60})["'`]/g)].map((m) => m[1].trim());
    const terms = new Set<string>();
    for (const literal of literals) {
      for (const [name, pattern] of SPECIALTY_TERMS) {
        const at = literal.search(pattern);
        if (at === 0) terms.add(name);
      }
    }
    if (terms.size >= 2) found.push(match[0].slice(0, 120));
  }
  return found;
}

describe("fonte única de especialidades (LSX ao vivo)", () => {
  it("o detector pega uma lista fixa", () => {
    expect(fixedListsIn(`const x = ["Cardiologia", "Pediatria"];`)).toHaveLength(1);
    expect(
      fixedListsIn(`[{ id: 1, name: "Psicologia" }, { id: 2, name: "Nutrição" }]`),
    ).toHaveLength(1);
    expect(fixedListsIn(`const x = ["Especialidade simulada A"];`)).toHaveLength(0);
  });

  it("não existe lista fixa de especialidades no código nem nas migrations novas", () => {
    const violations: string[] = [];
    for (const dir of SCAN_DIRS) {
      for (const file of files(join(root, dir))) {
        const rel = relative(root, file).replace(/\\/g, "/");
        if (ALLOWED.has(rel)) continue;
        for (const hit of fixedListsIn(readFileSync(file, "utf8")))
          violations.push(`${rel}: ${hit}`);
      }
    }
    // Migrations: a partir desta frente, nenhuma semeia especialidades.
    for (const file of files(join(root, "supabase/migrations"))) {
      const name = file.replace(/\\/g, "/").split("/").pop() ?? "";
      if (name < "20261026920000") continue;
      const text = readFileSync(file, "utf8");
      for (const statement of text.split(";")) {
        const terms = SPECIALTY_TERMS.filter(([, pattern]) => pattern.test(statement));
        if (terms.length >= 2 && /insert|values|jsonb/i.test(statement))
          violations.push(`${name}: ${statement.trim().slice(0, 120)}`);
      }
    }
    expect(violations).toEqual([]);
  });

  it("nenhum ponto chama a LSX de especialidades sem passar pelo módulo único", () => {
    const callers = files(join(root, "supabase/functions"))
      .filter((file) => readFileSync(file, "utf8").includes("listSpecialties("))
      .map((file) => relative(root, file).replace(/\\/g, "/"))
      .filter((rel) => rel !== "supabase/functions/_shared/mobmedical.ts");
    for (const rel of callers) {
      expect(readFileSync(join(root, rel), "utf8"), rel).toMatch(
        /liveSpecialtiesCache|normalizeSpecialties/,
      );
    }
    expect(callers.length).toBeGreaterThan(0);
  });
});

describe("normalização da resposta da LSX", () => {
  it("mantém a lista inteira (mais de 100), sem duplicar, com preço", () => {
    const raw = Array.from({ length: 150 }, (_, index) => ({
      id: index + 1,
      name: `Esp ${index + 1}`,
    }));
    raw.push({ id: 1, name: "Esp 1" });
    const list = normalizeSpecialties(raw);
    expect(list).toHaveLength(150);
    expect(list[0]).toMatchObject({ priceRule: "ESPECIALISTA", subscriberCents: 9990 });
  });

  it("aceita resposta paginada ou embrulhada e outros nomes de campo", () => {
    expect(normalizeSpecialties({ results: [{ id: 3, name: "A" }] })).toHaveLength(1);
    expect(normalizeSpecialties({ data: [{ specialty_id: "9", nome: "B" }] })).toEqual([
      expect.objectContaining({ id: "9", name: "B" }),
    ]);
    expect(normalizeSpecialties([{ id: 4, name: "C", active: false }])).toEqual([]);
    expect(normalizeSlots({ days: ["2026-11-01", "2026-11-01"] })).toEqual(["2026-11-01"]);
    expect(normalizeDoctors([{ id: 7, name: "Dra.", is_real: true, cpf: "x" }])).toEqual([
      { id: 7, name: "Dra.", is_real: true },
    ]);
  });

  it("aplica a regra única de preço pelo nome", () => {
    const [psico, outra] = normalizeSpecialties([
      { id: 1, name: "Psicólogo" },
      { id: 2, name: "Qualquer outra" },
    ]);
    expect(psico).toMatchObject({ priceRule: "PSICOLOGIA_NUTRICAO", nonSubscriberCents: 7500 });
    expect(outra).toMatchObject({ priceRule: "ESPECIALISTA", nonSubscriberCents: 14990 });
    expect(specialtyLabel([{ id: 8, name: "X" }], "8")).toBe("X");
    expect(specialtyLabel([], "8")).toBe("8");
  });

  it("o preço bate com a ficha aprovada eden/09-consultas.md", () => {
    const ficha = readFileSync(join(root, "eden", "09-consultas.md"), "utf8");
    const cents = (label: string) =>
      [
        ...(ficha.match(new RegExp(`\\|\\s*${label}[^\\n]*`))?.[0] ?? "").matchAll(
          /R\$([\d.]+),(\d{2})/g,
        ),
      ].map((m) => Number(m[1].replace(/\./g, "")) * 100 + Number(m[2]));
    expect(cents("Especialista médico")).toEqual([
      CONSULTATION_PRICE_RULES.ESPECIALISTA.nonSubscriberCents,
      CONSULTATION_PRICE_RULES.ESPECIALISTA.subscriberCents,
    ]);
    for (const label of ["Psicologia", "Nutrição"])
      expect(cents(label)).toEqual([
        CONSULTATION_PRICE_RULES.PSICOLOGIA_NUTRICAO.nonSubscriberCents,
        CONSULTATION_PRICE_RULES.PSICOLOGIA_NUTRICAO.subscriberCents,
      ]);
    expect(formatConsultationPriceList()).toContain("R$149,90; assinante: R$99,90");
  });

  it("cache curto: reaproveita dentro do prazo e não guarda lista vazia", async () => {
    let now = 0;
    const cache = createSpecialtiesCache(60_000, () => now);
    let calls = 0;
    const load = async () => {
      calls += 1;
      return calls === 1 ? [] : [{ id: 1, name: "A" }];
    };
    expect(await cache.get("k", load)).toEqual([]);
    expect(await cache.get("k", load)).toHaveLength(1);
    expect(await cache.get("k", load)).toHaveLength(1);
    expect(calls).toBe(2);
    now = 61_000;
    await cache.get("k", load);
    expect(calls).toBe(3);
  });
});

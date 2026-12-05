/**
 * Pesos de afinidade por produto na tela da Base de Leads: da lista de regras do Cofre para o
 * formulário e de volta. A nota do contato é a nota inicial mais os pesos que casam, de 0 a 100.
 * O Cofre valida cada regra de novo; aqui só se evita mandar lixo.
 */
export type AffinityRule = { type: string; key: string; weight: number };

export const FIXED_RULE_GROUPS: Array<{
  type: "email" | "porte" | "abertura" | "abertura_b2b" | "socios" | "ifood" | "ifood_b2b";
  title: string;
  items: Array<[key: string, label: string]>;
}> = [
  {
    type: "email",
    title: "E-mail válido (somente o indicador é armazenado)",
    items: [
      ["mei", "MEI (sinal fraco)"],
      ["b2b", "B2B (contato direto)"],
    ],
  },
  {
    type: "porte",
    title: "Porte da empresa (B2B)",
    items: [
      ["mei", "MEI (ignorado para o perfil MEI)"],
      ["me", "Microempresa"],
      ["epp", "Pequeno porte"],
      ["demais", "Demais portes"],
    ],
  },
  {
    type: "abertura",
    title: "Tempo de abertura (MEI)",
    items: [
      ["ate_1", "Até 1 ano"],
      ["1_3", "De 1 a 3 anos"],
      ["3_5", "De 3 a 5 anos"],
      ["5_10", "De 5 a 10 anos"],
      ["mais_10", "Mais de 10 anos"],
    ],
  },
  {
    type: "abertura_b2b",
    title: "Tempo de abertura (B2B)",
    items: [
      ["ate_1", "Até 1 ano"],
      ["1_3", "De 1 a 3 anos"],
      ["3_5", "De 3 a 5 anos"],
      ["5_10", "De 5 a 10 anos"],
      ["mais_10", "Mais de 10 anos"],
    ],
  },
  {
    type: "socios",
    title: "Sócios (B2B)",
    items: [
      ["1", "1 sócio"],
      ["2", "2 sócios"],
      ["3_mais", "3 sócios ou mais"],
    ],
  },
  { type: "ifood", title: "Marca iFood", items: [["sim", "Teve iFood (CNPJ ativo na Receita)"]] },
  {
    type: "ifood_b2b",
    title: "Marca iFood (B2B)",
    items: [["sim", "Teve iFood (CNPJ ativo na Receita)"]],
  },
];

export type AffinityForm = {
  base: string;
  fixed: Record<string, string>;
  cnae: Array<{ key: string; weight: string }>;
  region: Array<{ key: string; weight: string }>;
  cnaeB2b: Array<{ key: string; weight: string }>;
  regionB2b: Array<{ key: string; weight: string }>;
};

export const EMPTY_AFFINITY_FORM: AffinityForm = {
  base: "5",
  fixed: {},
  cnae: [],
  region: [],
  cnaeB2b: [],
  regionB2b: [],
};

export function rulesToForm(rules: AffinityRule[]): AffinityForm {
  const form: AffinityForm = {
    base: "0",
    fixed: {},
    cnae: [],
    region: [],
    cnaeB2b: [],
    regionB2b: [],
  };
  for (const rule of rules) {
    const weight = String(rule.weight);
    if (rule.type === "base") form.base = weight;
    else if (rule.type === "cnae") form.cnae.push({ key: rule.key, weight });
    else if (rule.type === "cnae_b2b") form.cnaeB2b.push({ key: rule.key, weight });
    else if (rule.type === "regiao") form.region.push({ key: rule.key, weight });
    else if (rule.type === "regiao_b2b") form.regionB2b.push({ key: rule.key, weight });
    else form.fixed[`${rule.type}:${rule.key}`] = weight;
  }
  return form;
}

const parseWeight = (value: string): number | null => {
  const text = value.trim();
  if (text === "") return 0;
  const n = Number(text);
  return Number.isInteger(n) && n >= -100 && n <= 100 ? n : null;
};

/** Do formulário para as regras. Peso vazio ou zero não vira regra. */
export function formToRules(form: AffinityForm): { rules: AffinityRule[]; errors: string[] } {
  const rules: AffinityRule[] = [];
  const errors: string[] = [];
  const base = parseWeight(form.base);
  if (base === null || base < 0) errors.push("A nota inicial vai de 0 a 100.");
  else rules.push({ type: "base", key: "base", weight: base });
  for (const group of FIXED_RULE_GROUPS) {
    for (const [key, label] of group.items) {
      const weight = parseWeight(form.fixed[`${group.type}:${key}`] ?? "");
      if (weight === null) errors.push(`${label}: o peso vai de -100 a 100.`);
      else if (weight !== 0) rules.push({ type: group.type, key, weight });
    }
  }
  const seen = new Set<string>();
  const parsePairs = (
    rows: Array<{ key: string; weight: string }>,
    type: "cnae" | "cnae_b2b" | "regiao" | "regiao_b2b",
  ) => {
    for (const row of rows) {
      if (row.key.trim() === "" && row.weight.trim() === "") continue;
      const cnae = type === "cnae" || type === "cnae_b2b";
      const key = cnae ? row.key.replace(/\D/g, "") : row.key.trim().toUpperCase();
      const profile = type.endsWith("b2b") ? "b2b" : "mei";
      const weight = parseWeight(row.weight);
      const id = `${profile}:${cnae ? "c" : "r"}:${key}`;
      if (cnae && !/^[0-9]{2,7}$/.test(key)) errors.push("O CNAE tem de 2 a 7 números.");
      else if (!cnae && !/^([A-Z]{2}|[0-9]{2})$/.test(key))
        errors.push("A região é uma UF (PR) ou um DDD (41).");
      else if (weight === null)
        errors.push(`${cnae ? "CNAE" : "Região"} ${key}: o peso vai de -100 a 100.`);
      else if (seen.has(id)) errors.push(`${cnae ? "CNAE" : "Região"} ${key} aparece duas vezes.`);
      else {
        seen.add(id);
        if (weight !== 0) rules.push({ type, key, weight });
      }
    }
  };
  parsePairs(form.cnae, "cnae");
  parsePairs(form.cnaeB2b, "cnae_b2b");
  parsePairs(form.region, "regiao");
  parsePairs(form.regionB2b, "regiao_b2b");
  return { rules, errors };
}

export type AffinityTarget = { type: "ddd" | "cidade"; uf: string; key: string };

/** Valida um alvo digitado: DDD (2 números) ou cidade com UF. */
export function parseTargetInput(
  kind: "ddd" | "cidade",
  value: string,
  uf: string,
): AffinityTarget | string {
  if (kind === "ddd") {
    const ddd = value.replace(/\D/g, "");
    return /^[0-9]{2}$/.test(ddd) ? { type: "ddd", uf: "", key: ddd } : "O DDD tem 2 números.";
  }
  const city = value.trim();
  const state = uf.trim().toUpperCase();
  if (city.length < 2) return "Escreva o nome da cidade.";
  if (!/^[A-Z]{2}$/.test(state)) return "Escreva a UF da cidade (por exemplo, PR).";
  return { type: "cidade", uf: state, key: city };
}

export const TARGET_LIMIT = 50;
export const CHANNEL_LABEL: Record<string, string> = {
  distancia: "Venda a distância (WhatsApp)",
  pap: "Porta a porta (em breve)",
};

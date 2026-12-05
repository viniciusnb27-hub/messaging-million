// Resumo diário do Supervisor do Flow (W7): a IA só RESUME os números que o SQL já calculou.
// Entrada: contagens e títulos de checagem (nenhum nome, telefone ou e-mail). Saída: 2 a 3 frases em português.
// Funções puras, testadas em tests/unit/supervisor-resumo.test.ts.

export const SUPERVISOR_RESUMO_MAX_TOKENS = 220;
export const SUPERVISOR_RESUMO_MAX_CHARS = 600;
export const SUPERVISOR_RESUMO_MAX_ITEMS = 5;

export const SUPERVISOR_RESUMO_SYSTEM =
  "Você é o Supervisor do Flow da Eva. Recebe números do dia e resume para a Diretoria em 2 ou 3 frases curtas, " +
  "em português do Brasil, sem inventar nada além dos números. Diga o que precisa de atenção primeiro e " +
  "o que foi corrigido. Não use listas, emojis nem dados pessoais.";

export type SupervisorResumoItem = {
  empresa_id: string;
  dia: string;
  checagens_hoje: number;
  problemas_abertos: number;
  novos_hoje: number;
  corrigidos_hoje: number;
  por_checagem: Array<{ titulo: string; abertos: number; severidade?: string }>;
};

const toInt = (value: unknown): number => {
  const parsed = Math.trunc(Number(value));
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
};

/** Lê o que a RPC eva_supervisor_resumo_pendentes devolve; ignora o que não tem a forma esperada. */
export function parseResumoItems(raw: unknown): SupervisorResumoItem[] {
  if (!Array.isArray(raw)) return [];
  const out: SupervisorResumoItem[] = [];
  for (const entry of raw.slice(0, SUPERVISOR_RESUMO_MAX_ITEMS)) {
    if (!entry || typeof entry !== "object") continue;
    const e = entry as Record<string, unknown>;
    if (typeof e.empresa_id !== "string" || typeof e.dia !== "string") continue;
    const checks = Array.isArray(e.por_checagem) ? e.por_checagem : [];
    out.push({
      empresa_id: e.empresa_id,
      dia: e.dia,
      checagens_hoje: toInt(e.checagens_hoje),
      problemas_abertos: toInt(e.problemas_abertos),
      novos_hoje: toInt(e.novos_hoje),
      corrigidos_hoje: toInt(e.corrigidos_hoje),
      por_checagem: checks
        .filter((c): c is Record<string, unknown> => !!c && typeof c === "object")
        .map((c) => ({
          titulo: String(c.titulo ?? "").slice(0, 80),
          abertos: toInt(c.abertos),
          severidade: typeof c.severidade === "string" ? c.severidade : undefined,
        }))
        .filter((c) => c.titulo && c.abertos > 0)
        .slice(0, 12),
    });
  }
  return out;
}

export function buildResumoPrompt(item: SupervisorResumoItem): string {
  const linhas = item.por_checagem.map((c) => `- ${c.titulo}: ${c.abertos}`);
  return [
    `Dia: ${item.dia}`,
    `Checagens feitas hoje: ${item.checagens_hoje}`,
    `Problemas abertos agora: ${item.problemas_abertos}`,
    `Problemas novos hoje: ${item.novos_hoje}`,
    `Corrigidos hoje: ${item.corrigidos_hoje}`,
    linhas.length ? `Abertos por checagem:\n${linhas.join("\n")}` : "Nenhum problema aberto.",
  ].join("\n");
}

/** Texto final: sem quebra de linha, sem e-mail nem número longo (telefone/CPF), no máximo 600 letras. */
export function sanitizeResumo(text: unknown): string | null {
  if (typeof text !== "string") return null;
  const limpo = text
    .replace(/[\w.+-]+@[\w-]+\.[\w.-]+/g, "")
    .replace(/\(?\d[\d .()-]{8,}\d/g, "")
    .replace(/\s+/g, " ")
    .trim();
  if (!limpo) return null;
  return limpo.length > SUPERVISOR_RESUMO_MAX_CHARS
    ? `${limpo.slice(0, SUPERVISOR_RESUMO_MAX_CHARS - 1).trimEnd()}…`
    : limpo;
}

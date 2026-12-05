// Commercial rules of the Manual da EVA. The words come from
// docs/empresa/status-do-cliente.md (the source of truth); the "em produção /
// em construção" seals come from docs/manual/regras-estado.json, a content file
// that is updated without touching the screen code.
import statusDoc from "../../../docs/empresa/status-do-cliente.md?raw";
import estadoRaw from "../../../docs/manual/regras-estado.json?raw";
import { splitCompanyDocTables } from "@/lib/eva/company-docs";

type EstadoFile = {
  atualizado: string;
  legenda: Record<RuleState, string>;
  status: Array<{
    id: string;
    nome: string;
    tom: string;
    icone: string;
    estado: string;
    nota: string;
  }>;
  regras: Array<{ id: string; secao: string; titulo: string; estado: string; nota?: string }>;
};
const estadoFile = JSON.parse(estadoRaw) as EstadoFile;

export type RuleState = "producao" | "desligada" | "construcao" | "confirmar";
export type StatusTone = "neutral" | "info" | "success" | "warning" | "danger";

export const RULE_STATE_LABEL: Record<RuleState, string> = estadoFile.legenda;

export const RULE_STATE_TONE: Record<RuleState, StatusTone> = {
  producao: "success",
  desligada: "info",
  construcao: "warning",
  confirmar: "neutral",
};

export type CommercialRule = {
  id: string;
  section: string;
  title: string;
  state: RuleState;
  note: string;
};

export type ClientStatusCard = {
  id: string;
  name: string;
  tone: StatusTone;
  icon: string;
  state: RuleState;
  stateNote: string;
  rule: string;
  generates: string;
  billing: string;
  messages: string;
  lsx: string;
};

export const COMMERCIAL_STATE_UPDATED = estadoFile.atualizado;

export const COMMERCIAL_RULES: readonly CommercialRule[] = estadoFile.regras.map((rule) => ({
  id: rule.id,
  section: rule.secao,
  title: rule.titulo,
  state: rule.estado as RuleState,
  note: rule.nota ?? "",
}));

export function rulesOfSection(section: string) {
  return COMMERCIAL_RULES.filter((rule) => rule.section === section);
}

const plain = (cell: string) => cell.replace(/\*\*/g, "").trim();
const key = (cell: string) => plain(cell).normalize("NFD").replace(/[̀-ͯ]/g, "").toUpperCase();

export function buildStatusCards(markdown: string = statusDoc): ClientStatusCard[] {
  const tables = splitCompanyDocTables(markdown).flatMap((segment) =>
    segment.kind === "table" ? [segment] : [],
  );
  const definition = tables.find(
    (table) => key(table.header[0] ?? "") === "STATUS" && table.header.length === 3,
  );
  const matrix = tables.find((table) => table.header.some((cell) => key(cell) === "COBRANCA"));
  if (!definition || !matrix) return [];
  return estadoFile.status.flatMap((status) => {
    const row = definition.rows.find((cells) => key(cells[0] ?? "") === status.id);
    const facts = matrix.rows.find((cells) => key(cells[0] ?? "") === status.id);
    if (!row || !facts) return [];
    return [
      {
        id: status.id,
        name: status.nome,
        tone: status.tom as StatusTone,
        icon: status.icone,
        state: status.estado as RuleState,
        stateNote: status.nota,
        rule: plain(row[1] ?? ""),
        generates: plain(row[2] ?? ""),
        billing: plain(facts[1] ?? ""),
        messages: plain(facts[2] ?? ""),
        lsx: plain(facts[3] ?? ""),
      },
    ];
  });
}

export const CLIENT_STATUS_CARDS: readonly ClientStatusCard[] = buildStatusCards();

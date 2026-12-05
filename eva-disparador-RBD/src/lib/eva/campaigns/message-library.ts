import {
  VARIAVEIS,
  comporMensagem,
  criarRandom,
  derivarFatos,
  distanciaSimhash,
  expandirOpcoes,
  extrairFatos,
  simhash,
  verificarConformidade,
  type Etapa,
  type FaixaHorario,
  type FatoChave,
  type LeadInput,
  type Parte,
  type Peca,
  type SegmentoDef,
} from "../../../../supabase/functions/_shared/mensagensVariadas.ts";

/**
 * Lógica pura da Biblioteca de mensagens (aba de Campanhas): leitura defensiva do que o banco
 * devolve, selos, vencedora, validação do texto, parecença, leads fictícios, prévia e amostra.
 * Sem rede e sem tela, para testar sem banco.
 */

export type { Etapa, Parte, FatoChave, FaixaHorario };

// ── Tipos do que o banco devolve ─────────────────────────────────────────────────────────

export type StatusPeca =
  | "aguardando_aprovacao"
  | "aprovada"
  | "pausada"
  | "pausada_auto"
  | "reprovada"
  | "arquivada";

export type Audiencia = "mei" | "b2b";

export type PecaRow = {
  id: string;
  segmento: string;
  etapa: Etapa;
  parte: Parte;
  followupAposHoras: 24 | 72 | null;
  texto: string;
  fatos: FatoChave[];
  status: StatusPeca;
  origem: string;
  versao: number;
  motivoPausa: string | null;
  atualizadoEm: string | null;
  enviados: number;
  respostas: number;
  vendas: number;
  sair: number;
  bloqueios: number;
  peso: number;
};

export type SegmentoRow = {
  slug: string;
  nome: string;
  audiencia: Audiencia;
  cnaes: string[];
  ordem: number;
  horarios: FaixaHorario[];
  horarioChuva: Record<string, unknown> | null;
  ativo: boolean;
};

export type ConfigRow = {
  aprendizadoAtivo: boolean;
  tetoPct: number;
  amostraMinima: number;
  limiarSairPct: number;
  limiarBloqueioPct: number;
};

export type Arvore = {
  podeEditar: boolean;
  ligado: boolean;
  segmentos: SegmentoRow[];
  pecas: PecaRow[];
  config: ConfigRow | null;
};

export type HistoricoItem = {
  id: string;
  versao: number;
  tipo: "criacao" | "edicao" | "rollback" | "status";
  textoAntes: string | null;
  textoDepois: string | null;
  statusAntes: string | null;
  statusDepois: string | null;
  motivo: string | null;
  por: string | null;
  em: string | null;
};

export const CONFIG_PADRAO_BIBLIOTECA: ConfigRow = {
  aprendizadoAtivo: false,
  tetoPct: 0.03,
  amostraMinima: 200,
  limiarSairPct: 3,
  limiarBloqueioPct: 1,
};

// ── Leitura defensiva ────────────────────────────────────────────────────────────────────

function registro(valor: unknown): Record<string, unknown> {
  return valor !== null && typeof valor === "object" && !Array.isArray(valor)
    ? (valor as Record<string, unknown>)
    : {};
}
function lista(valor: unknown): unknown[] {
  return Array.isArray(valor) ? valor : [];
}
function texto(valor: unknown, padrao = ""): string {
  return typeof valor === "string" ? valor : padrao;
}
function textoOuNulo(valor: unknown): string | null {
  return typeof valor === "string" && valor !== "" ? valor : null;
}
function numero(valor: unknown, padrao = 0): number {
  if (typeof valor === "number" && Number.isFinite(valor)) return valor;
  if (typeof valor === "string" && valor.trim() !== "" && Number.isFinite(Number(valor))) {
    return Number(valor);
  }
  return padrao;
}
function booleano(valor: unknown, padrao = false): boolean {
  return typeof valor === "boolean" ? valor : padrao;
}

const ETAPAS_VALIDAS: readonly Etapa[] = ["abertura", "pos_resposta", "followup"];
const PARTES_VALIDAS: readonly Parte[] = ["saudacao", "gancho", "beneficio", "pergunta"];
const STATUS_VALIDOS: readonly StatusPeca[] = [
  "aguardando_aprovacao",
  "aprovada",
  "pausada",
  "pausada_auto",
  "reprovada",
  "arquivada",
];
const FATOS_VALIDOS: readonly FatoChave[] = [
  "atividade",
  "lugar",
  "tempo",
  "novo",
  "aniversario",
  "fantasia",
  "semana",
  "ifood",
];

function dentroDe<T extends string>(valor: unknown, validos: readonly T[]): T | null {
  return typeof valor === "string" && (validos as readonly string[]).includes(valor)
    ? (valor as T)
    : null;
}

export function lerPeca(bruto: unknown): PecaRow | null {
  const r = registro(bruto);
  const etapa = dentroDe(r.etapa, ETAPAS_VALIDAS);
  const parte = dentroDe(r.parte, PARTES_VALIDAS);
  const status = dentroDe(r.status, STATUS_VALIDOS);
  const id = texto(r.id);
  if (!id || !etapa || !parte || !status) return null;
  return {
    id,
    segmento: texto(r.segmento),
    etapa,
    parte,
    followupAposHoras:
      r.followupAposHoras === 24 || r.followupAposHoras === 72 ? r.followupAposHoras : null,
    texto: texto(r.texto),
    fatos: lista(r.fatos)
      .map((fato) => dentroDe(fato, FATOS_VALIDOS))
      .filter((fato): fato is FatoChave => fato !== null),
    status,
    origem: texto(r.origem, "editor"),
    versao: numero(r.versao, 1),
    motivoPausa: textoOuNulo(r.motivoPausa),
    atualizadoEm: textoOuNulo(r.atualizadoEm),
    enviados: numero(r.enviados),
    respostas: numero(r.respostas),
    vendas: numero(r.vendas),
    sair: numero(r.sair),
    bloqueios: numero(r.bloqueios),
    peso: numero(r.peso, 1),
  };
}

function lerFaixas(bruto: unknown): FaixaHorario[] {
  const faixas: FaixaHorario[] = [];
  for (const item of lista(bruto)) {
    const r = registro(item);
    const inicio = texto(r.inicio);
    const fim = texto(r.fim);
    if (inicio && fim) faixas.push({ inicio, fim });
  }
  return faixas;
}

export function lerSegmento(bruto: unknown): SegmentoRow | null {
  const r = registro(bruto);
  const slug = texto(r.slug);
  if (!slug) return null;
  const chuva = r.horario_chuva ?? r.horarioChuva;
  return {
    slug,
    nome: texto(r.nome, slug),
    audiencia: r.audiencia === "b2b" ? "b2b" : "mei",
    cnaes: lista(r.cnaes).filter((cnae): cnae is string => typeof cnae === "string"),
    ordem: numero(r.ordem, 100),
    horarios: lerFaixas(r.horarios),
    horarioChuva: chuva !== null && typeof chuva === "object" ? registro(chuva) : null,
    ativo: booleano(r.ativo, true),
  };
}

export function lerConfig(bruto: unknown): ConfigRow | null {
  const r = registro(bruto);
  if (Object.keys(r).length === 0) return null;
  const base = CONFIG_PADRAO_BIBLIOTECA;
  return {
    aprendizadoAtivo: booleano(r.aprendizado_ativo, base.aprendizadoAtivo),
    tetoPct: numero(r.teto_pct, base.tetoPct),
    amostraMinima: numero(r.amostra_minima, base.amostraMinima),
    limiarSairPct: numero(r.limiar_sair_pct, base.limiarSairPct),
    limiarBloqueioPct: numero(r.limiar_bloqueio_pct, base.limiarBloqueioPct),
  };
}

export function lerArvore(bruto: unknown): Arvore {
  const r = registro(bruto);
  return {
    podeEditar: booleano(r.podeEditar),
    ligado: booleano(r.ligado),
    segmentos: lista(r.segmentos)
      .map(lerSegmento)
      .filter((s): s is SegmentoRow => s !== null)
      .sort((a, b) => a.ordem - b.ordem || a.nome.localeCompare(b.nome, "pt-BR")),
    pecas: lista(r.pecas)
      .map(lerPeca)
      .filter((p): p is PecaRow => p !== null),
    config: lerConfig(r.config),
  };
}

export function lerHistorico(bruto: unknown): HistoricoItem[] {
  const itens: HistoricoItem[] = [];
  for (const item of lista(bruto)) {
    const r = registro(item);
    const id = texto(r.id);
    const tipo = dentroDe(r.tipo, ["criacao", "edicao", "rollback", "status"] as const);
    if (!id || !tipo) continue;
    itens.push({
      id,
      versao: numero(r.versao, 1),
      tipo,
      textoAntes: textoOuNulo(r.textoAntes),
      textoDepois: textoOuNulo(r.textoDepois),
      statusAntes: textoOuNulo(r.statusAntes),
      statusDepois: textoOuNulo(r.statusDepois),
      motivo: textoOuNulo(r.motivo),
      por: textoOuNulo(r.por),
      em: textoOuNulo(r.em),
    });
  }
  return itens;
}

// ── Rótulos em português ─────────────────────────────────────────────────────────────────

export const ETAPAS: ReadonlyArray<{ chave: Etapa; rotulo: string; ajuda: string }> = [
  {
    chave: "abertura",
    rotulo: "1ª mensagem",
    ajuda: "A abertura da conversa. Não vende: se apresenta e faz uma pergunta fácil.",
  },
  {
    chave: "pos_resposta",
    rotulo: "Pós-resposta",
    ajuda: "O que a Eva diz depois que a pessoa responde.",
  },
  {
    chave: "followup",
    rotulo: "Follow-up",
    ajuda: "A mensagem de retomada, quando a pessoa não respondeu.",
  },
];

export const PARTES: ReadonlyArray<{ chave: Parte; rotulo: string; ajuda: string }> = [
  { chave: "saudacao", rotulo: "Saudação", ajuda: "Como a mensagem começa." },
  { chave: "gancho", rotulo: "Gancho", ajuda: "O motivo do contato, citando algo do negócio." },
  { chave: "beneficio", rotulo: "Benefício", ajuda: "O que a pessoa ganha ao continuar." },
  { chave: "pergunta", rotulo: "Pergunta", ajuda: "A pergunta fácil que puxa a resposta." },
];

const PARTES_DA_ETAPA: Record<Etapa, readonly Parte[]> = {
  abertura: ["saudacao", "gancho", "pergunta"],
  pos_resposta: ["beneficio", "pergunta"],
  followup: ["saudacao", "gancho", "pergunta"],
};

export function rotuloEtapa(etapa: Etapa): string {
  return ETAPAS.find((item) => item.chave === etapa)?.rotulo ?? etapa;
}
export function rotuloParte(parte: Parte): string {
  return PARTES.find((item) => item.chave === parte)?.rotulo ?? parte;
}

/** Partes que a etapa usa, mais qualquer parte que já tenha peça guardada. */
export function partesDaEtapa(etapa: Etapa, pecas: readonly PecaRow[] = []): Parte[] {
  const usadas = new Set<Parte>(PARTES_DA_ETAPA[etapa]);
  for (const peca of pecas) if (peca.etapa === etapa) usadas.add(peca.parte);
  return PARTES.map((parte) => parte.chave).filter((chave) => usadas.has(chave));
}

export type TomSelo = "neutral" | "info" | "success" | "warning" | "danger";
export type Selo = { texto: string; tom: TomSelo };

const SELO_STATUS: Record<StatusPeca, Selo> = {
  aprovada: { texto: "Ativa", tom: "success" },
  aguardando_aprovacao: { texto: "Aguardando aprovação", tom: "warning" },
  pausada: { texto: "Pausada", tom: "neutral" },
  pausada_auto: { texto: "Pausada sozinha", tom: "warning" },
  reprovada: { texto: "Reprovada", tom: "danger" },
  arquivada: { texto: "Arquivada", tom: "neutral" },
};

export function selosDaPeca(peca: PecaRow, vencedora: boolean): Selo[] {
  const selos = [SELO_STATUS[peca.status]];
  if (vencedora) selos.push({ texto: "Vencedora", tom: "info" });
  return selos;
}

const FATO_ROTULO: Record<FatoChave, string> = {
  atividade: "atividade do negócio",
  lugar: "bairro ou cidade",
  tempo: "anos de empresa",
  novo: "empresa aberta este ano",
  aniversario: "mês de aniversário do CNPJ",
  fantasia: "nome fantasia",
  semana: "segunda ou sexta-feira",
  ifood: "está no iFood",
};

export function rotuloFato(fato: FatoChave): string {
  return FATO_ROTULO[fato];
}

// ── Contagens e resultados ───────────────────────────────────────────────────────────────

export type FiltroNo = { segmento?: string; etapa?: Etapa; parte?: Parte };

export function contarPecas(
  pecas: readonly PecaRow[],
  filtro: FiltroNo = {},
): { total: number; aguardando: number } {
  let total = 0;
  let aguardando = 0;
  for (const peca of pecas) {
    if (filtro.segmento !== undefined && peca.segmento !== filtro.segmento) continue;
    if (filtro.etapa !== undefined && peca.etapa !== filtro.etapa) continue;
    if (filtro.parte !== undefined && peca.parte !== filtro.parte) continue;
    if (peca.status === "arquivada") continue;
    total += 1;
    if (peca.status === "aguardando_aprovacao") aguardando += 1;
  }
  return { total, aguardando };
}

export function taxaPct(parteDoTotal: number, total: number): number | null {
  if (!(total > 0)) return null;
  return (parteDoTotal / total) * 100;
}

export function formatarPct(valor: number | null): string {
  if (valor === null) return "—";
  return `${valor.toLocaleString("pt-BR", { maximumFractionDigits: 1, minimumFractionDigits: 0 })}%`;
}

export function formatarNumero(valor: number): string {
  return valor.toLocaleString("pt-BR", { maximumFractionDigits: 0 });
}

export function formatarPeso(valor: number): string {
  return `${valor.toLocaleString("pt-BR", { maximumFractionDigits: 2, minimumFractionDigits: 0 })}x`;
}

type LimitesVencedora = Pick<ConfigRow, "amostraMinima" | "limiarSairPct" | "limiarBloqueioPct">;

/**
 * Peça vencedora: a de maior taxa de resposta do mesmo segmento, etapa e parte, com amostra
 * mínima de envios e sem SAIR nem bloqueio acima dos limites. Só vale quando há pelo menos
 * duas versões em condições de comparar, e empate no topo não coroa ninguém.
 */
export function pecasVencedoras(
  pecas: readonly PecaRow[],
  limites?: Partial<LimitesVencedora> | null,
): Set<string> {
  const amostra = limites?.amostraMinima ?? CONFIG_PADRAO_BIBLIOTECA.amostraMinima;
  const limiteSair = limites?.limiarSairPct ?? CONFIG_PADRAO_BIBLIOTECA.limiarSairPct;
  const limiteBloqueio = limites?.limiarBloqueioPct ?? CONFIG_PADRAO_BIBLIOTECA.limiarBloqueioPct;
  const grupos = new Map<string, PecaRow[]>();
  for (const peca of pecas) {
    if (peca.status !== "aprovada" || peca.enviados < amostra || peca.enviados <= 0) continue;
    if ((peca.sair / peca.enviados) * 100 > limiteSair) continue;
    if ((peca.bloqueios / peca.enviados) * 100 > limiteBloqueio) continue;
    const chave = `${peca.segmento}|${peca.etapa}|${peca.parte}`;
    grupos.set(chave, [...(grupos.get(chave) ?? []), peca]);
  }
  const vencedoras = new Set<string>();
  for (const grupo of grupos.values()) {
    if (grupo.length < 2) continue;
    const ordenado = [...grupo].sort((a, b) => b.respostas / b.enviados - a.respostas / a.enviados);
    const melhor = ordenado[0].respostas / ordenado[0].enviados;
    const segundo = ordenado[1].respostas / ordenado[1].enviados;
    if (melhor > 0 && melhor > segundo) vencedoras.add(ordenado[0].id);
  }
  return vencedoras;
}

// ── Data, autor e erros ──────────────────────────────────────────────────────────────────

/** dd/mm/aaaa hh:mm no horário de Brasília. */
export function formatarDataHora(iso: string | null): string {
  if (!iso) return "—";
  const data = new Date(iso);
  if (Number.isNaN(data.getTime())) return "—";
  const partes = new Intl.DateTimeFormat("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(data);
  const pegar = (tipo: string) => partes.find((parte) => parte.type === tipo)?.value ?? "";
  return `${pegar("day")}/${pegar("month")}/${pegar("year")} ${pegar("hour")}:${pegar("minute")}`;
}

/** Nunca mostra id: "Você", "Outra pessoa da equipe" ou "Sistema" (mudança automática). */
export function rotuloAutor(por: string | null, usuarioId: string | null | undefined): string {
  if (!por) return "Sistema";
  return usuarioId && por === usuarioId ? "Você" : "Outra pessoa da equipe";
}

export function rotuloTipoHistorico(tipo: HistoricoItem["tipo"]): string {
  switch (tipo) {
    case "criacao":
      return "Versão criada";
    case "edicao":
      return "Texto alterado";
    case "rollback":
      return "Voltou para uma versão anterior";
    case "status":
      return "Mudança de situação";
  }
}

export function rotuloStatus(status: string | null): string {
  if (!status) return "—";
  return (STATUS_VALIDOS as readonly string[]).includes(status)
    ? SELO_STATUS[status as StatusPeca].texto
    : status;
}

const TEM_ACENTO_OU_PALAVRA_PT = /[ãõçáéíóúâêô]|\b(não|você|peça|texto|segmento|horário)\b/i;

/** Frase em português para um erro do banco (42501 e companhia). Nunca devolve texto técnico. */
export function explicarErro(erro: unknown): string {
  const r = registro(erro);
  const codigo = texto(r.code);
  const mensagem = texto(r.message);
  if (codigo === "42501") {
    return "Você não tem permissão para alterar a biblioteca. Só a Diretoria e o gestor de marketing editam.";
  }
  if (codigo === "P0002") {
    return "Não encontramos este item. Atualize a tela e tente de novo.";
  }
  if (codigo === "23505") return "Já existe um item igual a este.";
  if (codigo === "22023" && mensagem && TEM_ACENTO_OU_PALAVRA_PT.test(mensagem)) return mensagem;
  if (codigo === "22023") return "Os dados enviados não foram aceitos. Confira e tente de novo.";
  if (mensagem && TEM_ACENTO_OU_PALAVRA_PT.test(mensagem) && codigo !== "") return mensagem;
  return "Não foi possível concluir agora. Tente de novo em alguns segundos.";
}

// ── Variáveis do editor ──────────────────────────────────────────────────────────────────

export { VARIAVEIS };

/** Insere {variável} na posição do cursor (ou no lugar da seleção) e devolve o cursor novo. */
export function inserirVariavel(
  textoAtual: string,
  inicio: number,
  fim: number,
  chave: string,
): { texto: string; cursor: number } {
  const de = Math.max(0, Math.min(inicio, textoAtual.length));
  const ate = Math.max(de, Math.min(fim, textoAtual.length));
  const marca = `{${chave}}`;
  return {
    texto: `${textoAtual.slice(0, de)}${marca}${textoAtual.slice(ate)}`,
    cursor: de + marca.length,
  };
}

export type ExtrasFatos = { aniversario: boolean; novo: boolean };

export function extrasDosFatos(fatos: readonly FatoChave[]): ExtrasFatos {
  return { aniversario: fatos.includes("aniversario"), novo: fatos.includes("novo") };
}

/** Fatos da peça: o que as variáveis exigem (derivarFatos) mais aniversário/empresa nova. */
export function fatosDaPeca(textoPeca: string, extras: Partial<ExtrasFatos> = {}): FatoChave[] {
  const adicionais: FatoChave[] = [];
  if (extras.aniversario) adicionais.push("aniversario");
  if (extras.novo) adicionais.push("novo");
  return derivarFatos(textoPeca, adicionais);
}

// ── Leads fictícios e prévia ─────────────────────────────────────────────────────────────

export type LeadFicticio = { id: string; rotulo: string; lead: LeadInput };

function anoEMesDeSaoPaulo(agora: Date): { ano: number; mes: number } {
  const partes = new Intl.DateTimeFormat("en-GB", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(agora);
  const pegar = (tipo: string) => Number(partes.find((p) => p.type === tipo)?.value ?? "0");
  return { ano: pegar("year"), mes: pegar("month") };
}

function abertura(ano: number, mes: number): string {
  return `${ano}-${String(mes).padStart(2, "0")}-15T12:00:00.000Z`;
}

/** Cinco contatos inventados (nomes e negócios fictícios), fixos para a prévia ser sempre igual. */
export function leadsFicticios(agora: Date): LeadFicticio[] {
  const { ano, mes } = anoEMesDeSaoPaulo(agora);
  const outroMes = (mes % 12) + 1;
  return [
    {
      id: "ficticio-1",
      rotulo: "Salão de beleza no Batel, em Curitiba (3 anos, faz aniversário este mês)",
      lead: {
        mei: true,
        razaoSocial: "MARIA SILVA SANTOS 12345678901",
        nomeFantasia: "Studio Bela Forma",
        cnae: "9602501",
        bairro: "Batel",
        cidade: "Curitiba",
        dataAbertura: abertura(ano - 3, mes),
      },
    },
    {
      id: "ficticio-2",
      rotulo: "Lanchonete na Cidade Baixa, em Porto Alegre (aberta este ano)",
      lead: {
        mei: true,
        razaoSocial: "JOAO PEREIRA LIMA 98765432100",
        nomeFantasia: null,
        cnae: "5611203",
        bairro: "Cidade Baixa",
        cidade: "Porto Alegre",
        dataAbertura: `${ano}-01-01T00:00:00.000Z`,
      },
    },
    {
      id: "ficticio-3",
      rotulo: "Frete em São José dos Pinhais, região de Curitiba (sem nome confiável)",
      lead: {
        mei: true,
        razaoSocial: "MEI 12345678000190",
        nomeFantasia: null,
        cnae: "4930201",
        bairro: null,
        cidade: "São José dos Pinhais",
        dataAbertura: abertura(ano - 7, outroMes),
      },
    },
    {
      id: "ficticio-4",
      rotulo: "Obras e reformas no Sarandi, em Porto Alegre (2 anos)",
      lead: {
        mei: true,
        razaoSocial: "ANA PAULA SOUZA 55566677788",
        nomeFantasia: "AP Reformas",
        cnae: "4399103",
        bairro: "Sarandi",
        cidade: "Porto Alegre",
        dataAbertura: abertura(ano - 2, outroMes),
      },
    },
    {
      id: "ficticio-5",
      rotulo: "Oficina no Centro de Canoas, região de Porto Alegre (10 anos)",
      lead: {
        mei: true,
        razaoSocial: "CARLOS EDUARDO RAMOS 33344455566",
        nomeFantasia: "Auto Mecânica Ramos",
        cnae: "4520001",
        bairro: "Centro",
        cidade: "Canoas",
        dataAbertura: abertura(ano - 10, outroMes),
      },
    },
  ];
}

function removerAcentos(valor: string): string {
  return valor.normalize("NFD").replace(/[̀-ͯ]/g, "");
}

export type Previa = {
  leadId: string;
  rotulo: string;
  texto: string;
  /** false quando falta dado do contato que a peça exige (ela não seria usada nele). */
  usaria: boolean;
  faltando: string[];
};

/** Mostra a peça como sairia para um contato fictício (variáveis trocadas, [a|b] sorteado). */
export function renderizarPeca(
  textoPeca: string,
  fatosPeca: readonly FatoChave[],
  alvo: LeadFicticio,
  agora: Date,
  audiencia: Audiencia = "mei",
): Previa {
  const lead: LeadInput = { ...alvo.lead, mei: audiencia === "mei" };
  const fatos = extrairFatos(lead, agora);
  const valores: Record<string, string> = {
    primeiro_nome: fatos.nome ?? "",
    atividade: fatos.ramo ?? "",
    negocio: fatos.negocio ?? "",
    bairro_ou_cidade: fatos.lugar ?? "",
    anos_empresa: fatos.anosTxt ?? "",
    saudacao_hora: fatos.momento,
    semana: fatos.semana ?? "",
    fantasia: fatos.fantasia ?? "",
  };
  const expandido = expandirOpcoes(textoPeca, criarRandom(`previa:${alvo.id}`));
  const base =
    valores.primeiro_nome === "" ? expandido.replace(/[,\s]*\{primeiro_nome\}/g, "") : expandido;
  const preenchido = base.replace(/\{(\w+)\}/g, (marca: string, chave: string) =>
    chave in valores ? valores[chave] : marca,
  );
  const limpo = preenchido
    .replace(/\s+([,.!?])/g, "$1")
    .replace(/ {2,}/g, " ")
    .trim();
  const faltando = fatosPeca.filter((fato) => !fatos.disponiveis.has(fato)).map(rotuloFato);
  return {
    leadId: alvo.id,
    rotulo: alvo.rotulo,
    texto: limpo,
    usaria: faltando.length === 0,
    faltando,
  };
}

// ── Validação do texto ao salvar ─────────────────────────────────────────────────────────

/** Tamanho máximo por parte (gancho e pergunta: 140). O banco aceita até 400. */
export const LIMITE_CARACTERES: Record<Parte, number> = {
  saudacao: 100,
  gancho: 140,
  beneficio: 220,
  pergunta: 140,
};

export const DISTANCIA_PARECIDA = 6;

const CODIGOS_IGNORADOS = new Set([
  // A identificação MobiMedical, o SAIR e a contagem de perguntas são colocados pelo código.
  "sem_identificacao_empresa",
  "sem_identificacao_eva",
  "sem_sair",
  "perguntas_fora_de_1_a_2",
]);

function exemploDe(chave: string): string | null {
  return VARIAVEIS.find((variavel) => variavel.chave === chave)?.exemplo ?? null;
}

/** Texto como a pior mensagem possível: variáveis com exemplo e, nos [a|b], a opção mais longa. */
function textoCheio(textoPeca: string): string {
  const semOpcoes = textoPeca.replace(/\[([^[\]]*\|[^[\]]*)\]/g, (_marca, grupo: string) =>
    grupo.split("|").reduce((maior, atual) => (atual.length > maior.length ? atual : maior), ""),
  );
  return semOpcoes.replace(
    /\{(\w+)\}/g,
    (marca: string, chave: string) => exemploDe(chave) ?? marca,
  );
}

function moldeDaPeca(textoPeca: string): string {
  const primeiraOpcao = textoPeca.replace(
    /\[([^[\]]*\|[^[\]]*)\]/g,
    (_marca, grupo: string) => grupo.split("|")[0],
  );
  return primeiraOpcao.replace(/\{\w+\}/g, "§");
}

export type OutraVersao = { id: string; texto: string };

export type ResultadoValidacao = {
  erros: string[];
  parecida: { id: string; texto: string; distancia: number } | null;
  fatos: FatoChave[];
  tamanho: number;
  limite: number;
  ok: boolean;
};

export function validarPeca(entrada: {
  texto: string;
  etapa: Etapa;
  parte: Parte;
  outras: readonly OutraVersao[];
  idAtual?: string | null;
  extras?: Partial<ExtrasFatos>;
}): ResultadoValidacao {
  const { etapa, parte } = entrada;
  const limite = LIMITE_CARACTERES[parte];
  const corpo = entrada.texto.trim();
  const erros: string[] = [];
  const cheio = textoCheio(corpo);
  const fatos = fatosDaPeca(corpo, entrada.extras);

  if (entrada.extras?.aniversario && entrada.extras?.novo) {
    erros.push('Escolha só uma: "mês de aniversário" ou "empresa aberta este ano".');
  }

  if (corpo.length < 3) {
    erros.push("Escreva o texto da mensagem (pelo menos 3 letras).");
  } else {
    const desconhecidas = [...corpo.matchAll(/\{(\w+)\}/g)]
      .map((achado) => achado[1])
      .filter((chave) => exemploDe(chave) === null);
    if (desconhecidas.length > 0) {
      erros.push("Há uma variável que não existe. Use os botões para inserir as variáveis.");
    } else {
      const conformidade = verificarConformidade(cheio, { etapa, maxChars: limite });
      const problemas = conformidade.problemas.filter((p) => !CODIGOS_IGNORADOS.has(p));
      const frases: Record<string, string> = {
        longo: `O texto passou de ${limite} caracteres (tem cerca de ${cheio.length} quando as variáveis são preenchidas).`,
        marcador_sobrando: "Há chaves, colchetes ou símbolos sobrando no texto.",
        tratamento_generico: 'Não use tratamento genérico como "Prezado cliente".',
        link: "Não pode ter link.",
        preco: "Não pode ter preço nem forma de pagamento.",
        espaco_duplo: "Há espaço duplo no texto.",
        emoji_demais: "Use no máximo um emoji.",
        promessa_ou_gatilho:
          etapa === "abertura"
            ? 'A 1ª mensagem não pode ter "grátis", promoção, desconto, oferta, garantia nem chamada para clicar.'
            : "Tem promessa ou gatilho proibido (garantia, lucro, renda extra, urgência).",
      };
      for (const problema of problemas) {
        erros.push(frases[problema] ?? "O texto não passou na conferência automática.");
      }
    }
  }

  let parecida: ResultadoValidacao["parecida"] = null;
  if (corpo.length >= 3) {
    const meu = simhash(moldeDaPeca(corpo));
    for (const outra of entrada.outras) {
      if (outra.id === entrada.idAtual) continue;
      const distancia = distanciaSimhash(meu, simhash(moldeDaPeca(outra.texto)));
      if (distancia <= DISTANCIA_PARECIDA && (!parecida || distancia < parecida.distancia)) {
        parecida = { id: outra.id, texto: outra.texto, distancia };
      }
    }
  }

  return {
    erros,
    parecida,
    fatos,
    tamanho: cheio.length,
    limite,
    ok: erros.length === 0 && parecida === null,
  };
}

// ── Segmentos ────────────────────────────────────────────────────────────────────────────

export const JANELA_INICIO = "08:00";
export const JANELA_FIM = "20:00";

const HORA = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;

export function validarHorarios(faixas: readonly FaixaHorario[]): string[] {
  const erros: string[] = [];
  for (const faixa of faixas) {
    if (!HORA.test(faixa.inicio) || !HORA.test(faixa.fim)) {
      erros.push("Preencha o começo e o fim de cada horário.");
      break;
    }
    if (faixa.inicio < JANELA_INICIO || faixa.fim > JANELA_FIM) {
      erros.push("Os horários precisam ficar entre 08:00 e 20:00.");
      break;
    }
    if (faixa.inicio >= faixa.fim) {
      erros.push("Em cada horário, o fim precisa ser depois do começo.");
      break;
    }
  }
  const ordenadas = [...faixas]
    .filter((f) => HORA.test(f.inicio) && HORA.test(f.fim))
    .sort((a, b) => a.inicio.localeCompare(b.inicio));
  for (let i = 1; i < ordenadas.length; i++) {
    if (ordenadas[i].inicio < ordenadas[i - 1].fim) {
      erros.push("Os horários não podem se sobrepor.");
      break;
    }
  }
  return erros;
}

/** CNAEs separados por vírgula (ou espaço): só dígitos, de 2 a 7. Devolve também o que não deu. */
export function lerCnaes(entrada: string): { cnaes: string[]; invalidos: string[] } {
  const cnaes: string[] = [];
  const invalidos: string[] = [];
  for (const bruto of entrada.split(/[,;\s]+/)) {
    const item = bruto.trim();
    if (!item) continue;
    const digitos = item.replace(/[.\-/]/g, "");
    if (!/^\d{2,7}$/.test(digitos)) invalidos.push(item);
    else if (!cnaes.includes(digitos)) cnaes.push(digitos);
  }
  return { cnaes, invalidos };
}

export function slugDoSegmento(
  nome: string,
  audiencia: Audiencia,
  existentes: readonly string[],
): string {
  const miolo = removerAcentos(nome)
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
  const base = `${audiencia === "mei" ? "mei" : "b2b"}_${miolo || "segmento"}`.slice(0, 54);
  let candidato = base;
  let contador = 2;
  while (existentes.includes(candidato)) {
    candidato = `${base}_${contador}`;
    contador += 1;
  }
  return candidato;
}

export function validarSegmento(entrada: {
  nome: string;
  cnaesTexto: string;
  horarios: readonly FaixaHorario[];
}): string[] {
  const erros: string[] = [];
  const nome = entrada.nome.trim();
  if (nome.length < 2 || nome.length > 80) erros.push("O nome precisa ter de 2 a 80 letras.");
  const { invalidos } = lerCnaes(entrada.cnaesTexto);
  if (invalidos.length > 0) {
    erros.push(`CNAE inválido: ${invalidos.join(", ")}. Use só números, de 2 a 7 dígitos.`);
  }
  erros.push(...validarHorarios(entrada.horarios));
  return erros;
}

export function moverItem<T>(itens: readonly T[], de: number, para: number): T[] {
  if (de === para || de < 0 || de >= itens.length) return [...itens];
  const destino = Math.max(0, Math.min(para, itens.length - 1));
  const copia = [...itens];
  const [movido] = copia.splice(de, 1);
  copia.splice(destino, 0, movido);
  return copia;
}

export function rotuloAudiencia(audiencia: Audiencia): string {
  return audiencia === "mei" ? "MEI" : "Empresas";
}

export function resumoHorarios(faixas: readonly FaixaHorario[]): string {
  if (faixas.length === 0) return "Qualquer horário entre 08:00 e 20:00";
  return faixas.map((faixa) => `${faixa.inicio} às ${faixa.fim}`).join(", ");
}

// ── Amostra montada ──────────────────────────────────────────────────────────────────────

export type ItemAmostra =
  | { indice: number; rotulo: string; ok: true; bolhas: string[] }
  | { indice: number; rotulo: string; ok: false; motivo: string };

function comoSegmentoDef(segmento: SegmentoRow): SegmentoDef {
  return {
    slug: segmento.slug,
    nome: segmento.nome,
    audiencia: segmento.audiencia,
    cnaes: segmento.cnaes,
    ordem: segmento.ordem,
    horarios: segmento.horarios,
    ativo: segmento.ativo,
  };
}

function comoPeca(peca: PecaRow): Peca {
  return {
    id: peca.id,
    segmento: peca.segmento,
    parte: peca.parte,
    etapa: peca.etapa,
    texto: peca.texto,
    fatos: peca.fatos,
    followupAposHoras: peca.followupAposHoras ?? null,
    peso: 1,
  };
}

function motivoDaFalha(motivo: string, detalhe: readonly string[]): string {
  if (motivo === "sem_pecas") {
    const partes = detalhe
      .map((chave) => PARTES.find((parte) => parte.chave === chave)?.rotulo ?? chave)
      .join(", ");
    return partes
      ? `Faltam peças ativas para montar a mensagem (${partes}).`
      : "Faltam peças ativas para montar a mensagem.";
  }
  if (motivo === "nao_conforme") {
    return "A mensagem montada não passou na conferência automática. Revise as peças.";
  }
  return "A mensagem montada ficou parecida demais com outra.";
}

/**
 * Monta mensagens fictícias de prévia com peças aprovadas ou aguardando aprovação (e as
 * genéricas), usando o mesmo compositor do envio. Peças pendentes só aparecem nesta prévia;
 * o envio continua recebendo exclusivamente peças aprovadas pelo contexto seguro do banco.
 */
export function gerarAmostra(
  segmento: SegmentoRow,
  pecas: readonly PecaRow[],
  agora: Date,
  etapa: Etapa = "abertura",
  quantidade = 20,
  followupAposHoras: 24 | 72 = 24,
): ItemAmostra[] {
  const leads = leadsFicticios(agora);
  const pecasDaPrevia = pecas
    .filter((peca) => peca.status === "aprovada" || peca.status === "aguardando_aprovacao")
    .map(comoPeca);
  const defs = [comoSegmentoDef(segmento)];
  const itens: ItemAmostra[] = [];
  for (let indice = 0; indice < quantidade; indice++) {
    const base = leads[indice % leads.length];
    const cnae =
      segmento.cnaes.length > 0
        ? segmento.cnaes[indice % segmento.cnaes.length].padEnd(7, "0")
        : base.lead.cnae;
    const lead: LeadInput = { ...base.lead, mei: segmento.audiencia === "mei", cnae };
    const resultado = comporMensagem({
      lead,
      agora,
      seed: `amostra:${segmento.slug}:${etapa}:${indice}`,
      etapa,
      ...(etapa === "followup" ? { followupAposHoras } : {}),
      pecas: pecasDaPrevia,
      segmentos: defs,
    });
    itens.push(
      resultado.ok
        ? { indice, rotulo: base.rotulo, ok: true, bolhas: resultado.bolhas }
        : {
            indice,
            rotulo: base.rotulo,
            ok: false,
            motivo: motivoDaFalha(resultado.motivo, resultado.detalhe),
          },
    );
  }
  return itens;
}

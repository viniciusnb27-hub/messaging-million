// Biblioteca de mensagens variadas (compositor). Puro: sem Deno, sem rede e SEM IA no envio.
//
// A IA (Luna) só gera as peças, uma vez e depois uma vez por mês (ver mensagensVariadasRenovacao.ts).
// Aqui, na hora do envio, o código monta a mensagem a partir de peças aprovadas, do fato mais
// específico que existir sobre o lead e de um sorteio reprodutível (seed por lead):
//   1. a primeira mensagem NÃO vende: identifica a Eva/MobiMedical, cita um fato real e faz uma
//      pergunta fácil. Sem link, preço, "grátis" ou promessa. SAIR sempre no fim;
//   2. formatos (7) x quebra de linha x emoji x microvariações;
//   3. trava anti-repetição por parecença do "molde" (simhash sem os dados do lead) contra as
//      últimas mensagens do chip e do geral, e teto de uso diário por peça;
//   4. "sotaque" do chip: cada chip usa um subconjunto próprio das peças e dos formatos;
//   5. filtro de conformidade antes de qualquer envio.
// O texto idêntico no mesmo chip continua barrado pelo disparo seguro (S5, #943); esta trava
// é a segunda camada (texto parecido), não a substitui.

/** Slug do segmento (ex.: mei_beleza). Os segmentos vivem no banco e o dono edita (nome, CNAEs, ordem, horário). */
export type Segmento = string;

export type FaixaHorario = { inicio: string; fim: string };

export type SegmentoDef = {
  slug: Segmento;
  nome: string;
  audiencia: "mei" | "b2b";
  /** Prefixos de CNAE (apenas dígitos). Vazio = segmento genérico da audiência. */
  cnaes: string[];
  ordem: number;
  /** Melhores horários de envio (sempre dentro de 8h-20h). */
  horarios: FaixaHorario[];
  ativo?: boolean;
};

export const SEGMENTO_GENERICO_MEI = "mei_generico";
export const SEGMENTO_GENERICO_B2B = "b2b_generico";

export type Parte = "saudacao" | "gancho" | "pergunta" | "beneficio";
export type Etapa = "abertura" | "pos_resposta" | "followup";
export type FatoChave =
  | "atividade"
  | "lugar"
  | "tempo"
  | "novo"
  | "aniversario"
  | "fantasia"
  | "semana"
  | "ifood";

export type Peca = {
  id: string;
  produto?: string;
  segmento: Segmento;
  parte: Parte;
  etapa: Etapa;
  texto: string;
  fatos: FatoChave[];
  followupAposHoras?: 24 | 72 | null;
  /** Multiplicador do aprendizado (1 = neutro). */
  peso?: number;
};

export type LeadInput = {
  mei: boolean;
  razaoSocial?: string | null;
  nomeFantasia?: string | null;
  cnae?: string | null;
  bairro?: string | null;
  cidade?: string | null;
  /** Data de abertura do CNPJ (ISO). */
  dataAbertura?: string | null;
  /** `metadata.primeiro_nome` do contrato de dados; só vale se tiver apenas letras. */
  /** undefined = chave ausente (recalcula pela razão social); null ou inválido = sem nome. */
  primeiroNome?: string | null;
  /** mei | me | epp | demais (informativo). */
  porte?: string | null;
  /** Lead sem dados de empresa (não MEI): o formato 8 sai sem gancho. */
  generico?: boolean;
  /** `metadata.tem_ifood` = true do contrato de dados. */
  temIfood?: boolean | null;
};

export type Marca = "mobimedical" | "freemobi";
export const MARCAS: Record<Marca, string> = { mobimedical: "MobiMedical", freemobi: "FreeMobi" };

export function marcaValida(valor: unknown): Marca {
  const v = typeof valor === "string" ? valor.trim().toLowerCase() : "";
  return v === "freemobi" ? "freemobi" : "mobimedical";
}

/** Formato "Saudação, depois quem fala": 2 bolhas, sem follow-up. */
export const FORMATO_SAUDACAO_EVA = 8;

/** Sem resposta ao formato 8, a EVA não manda mais nada. */
export function formatoPermiteFollowup(formato: number | null | undefined): boolean {
  return formato !== FORMATO_SAUDACAO_EVA;
}

export type Recente = { simhash: string; formato: number };

export type EstadoEnvio = {
  /** Usos de hoje por peça, somando todos os chips. */
  usoHoje: Record<string, number>;
  /** Volume do dia (meta ou enviados hoje, o maior) para o teto de 3% por peça. */
  volumeDia: number;
  recentesChip: Recente[];
  recentesGeral: Recente[];
};

export type ConfigCompositor = {
  tetoPct: number;
  tetoMinimo: number;
  distanciaMinChip: number;
  distanciaMinGeral: number;
  maxChars: number;
  tentativas: number;
  fracaoChip: number;
  /** Força os formatos da campanha (ex.: [8]); null = sorteio normal por chip. */
  formatosPermitidos: number[] | null;
};

export const CONFIG_PADRAO: ConfigCompositor = {
  tetoPct: 0.03,
  tetoMinimo: 3,
  distanciaMinChip: 6,
  distanciaMinGeral: 3,
  maxChars: 320,
  tentativas: 10,
  fracaoChip: 0.7,
  formatosPermitidos: null,
};

// ── Sorteio reprodutível ─────────────────────────────────────────────────────────────────

/** xmur3: transforma texto em um número de 32 bits estável entre plataformas. */
export function hashSeed(text: string): number {
  let h = 1779033703 ^ text.length;
  for (let i = 0; i < text.length; i++) {
    h = Math.imul(h ^ text.charCodeAt(i), 3432918353);
    h = (h << 13) | (h >>> 19);
  }
  h = Math.imul(h ^ (h >>> 16), 2246822507);
  h = Math.imul(h ^ (h >>> 13), 3266489909);
  return (h ^ (h >>> 16)) >>> 0;
}

export type Random = () => number;

/** mulberry32 alimentado por `hashSeed`. Mesma seed, mesma sequência. */
export function criarRandom(seed: string): Random {
  let a = hashSeed(seed);
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Número estável em [0,1) para decisões do sotaque do chip. */
export function hash01(texto: string): number {
  return hashSeed(texto) / 4294967296;
}

function sortearPonderado<T>(itens: T[], peso: (item: T) => number, random: Random): T {
  const pesos = itens.map((item) => Math.max(0.0001, peso(item)));
  const total = pesos.reduce((soma, valor) => soma + valor, 0);
  let alvo = random() * total;
  for (let i = 0; i < itens.length; i++) {
    alvo -= pesos[i];
    if (alvo <= 0) return itens[i];
  }
  return itens[itens.length - 1];
}

function sortear<T>(itens: T[], random: Random): T {
  return itens[Math.min(itens.length - 1, Math.floor(random() * itens.length))];
}

// ── Fatos do lead ────────────────────────────────────────────────────────────────────────

const PALAVRAS_DE_EMPRESA = new Set([
  "LTDA",
  "ME",
  "MEI",
  "EPP",
  "EIRELI",
  "SA",
  "CIA",
  "COMERCIO",
  "COMERCIAL",
  "SERVICOS",
  "SERVICO",
  "EMPRESA",
  "INDUSTRIA",
  "DISTRIBUIDORA",
  "TRANSPORTES",
  "TRANSPORTE",
  "LOJA",
  "SALAO",
  "BAR",
  "MERCADO",
  "MERCADINHO",
  "ACADEMIA",
  "RESTAURANTE",
  "LANCHONETE",
  "PADARIA",
  "OFICINA",
  "CONSTRUCAO",
  "CONSTRUTORA",
  "OBRAS",
  "MODA",
  "CONFECCOES",
  "ESTETICA",
  "BELEZA",
  "CLINICA",
  "ESCOLA",
  "CURSOS",
  "CURSO",
  "ENSINO",
  "ASSOCIACAO",
  "GRUPO",
  "REPRESENTACOES",
  "CONSULTORIA",
  "ASSESSORIA",
  "MOTO",
  "AUTO",
  "PECAS",
  "ELETRO",
  "INFORMATICA",
  "TECNOLOGIA",
  "DE",
  "DA",
  "DO",
  "DOS",
  "DAS",
  "E",
  "EM",
  "NA",
  "NO",
]);

const ACENTOS_COMUNS: Record<string, string> = {
  jose: "José",
  joao: "João",
  antonio: "Antônio",
  lucia: "Lúcia",
  ines: "Inês",
  luis: "Luís",
  vitoria: "Vitória",
  andre: "André",
  cesar: "César",
  julio: "Júlio",
  fabio: "Fábio",
  marcia: "Márcia",
  monica: "Mônica",
  sergio: "Sérgio",
  helio: "Hélio",
  valeria: "Valéria",
  claudio: "Cláudio",
  patricia: "Patrícia",
  luciana: "Luciana",
  jessica: "Jéssica",
  adriano: "Adriano",
  flavia: "Flávia",
  debora: "Débora",
  simone: "Simone",
  rubens: "Rubens",
  ze: "Zé",
  gustavo: "Gustavo",
  cecilia: "Cecília",
  rosangela: "Rosângela",
  natalia: "Natália",
  tais: "Taís",
  mario: "Mário",
  agnes: "Agnes",
  sonia: "Sônia",
  barbara: "Bárbara",
};

function semAcento(texto: string): string {
  return texto.normalize("NFD").replace(/[̀-ͯ]/g, "");
}

function capitalizar(palavra: string): string {
  const baixa = palavra.toLocaleLowerCase("pt-BR");
  const chave = semAcento(baixa);
  if (ACENTOS_COMUNS[chave] && semAcento(ACENTOS_COMUNS[chave].toLowerCase()) === chave) {
    return ACENTOS_COMUNS[chave];
  }
  return baixa.charAt(0).toLocaleUpperCase("pt-BR") + baixa.slice(1);
}

/**
 * Primeiro nome do titular (MEI), tirado da razão social ("MARIA SILVA 12345678901").
 * Só devolve quando o dado é confiável; nome estranho ou ausente devolve null e a mensagem
 * sai sem nome (nunca "Prezado cliente").
 */
export function primeiroNomeMei(razaoSocial: string | null | undefined): string | null {
  const bruto = (razaoSocial ?? "").trim();
  if (!bruto) return null;
  const tokens = bruto.split(/\s+/);
  const letras: string[] = [];
  for (const token of tokens) {
    if (/\d/.test(token)) break; // a partir do CPF, o resto não é nome
    if (!/^[\p{L}'-]+$/u.test(token)) return null;
    letras.push(token);
  }
  if (letras.length < 2) return null; // nome e sobrenome: sem isso não é confiável
  if (letras.some((token) => PALAVRAS_DE_EMPRESA.has(semAcento(token).toUpperCase()))) {
    // "LOJA DO ZE 123", "MARIA COMERCIO 1": não é só o nome de uma pessoa.
    const primeiro = semAcento(letras[0]).toUpperCase();
    if (PALAVRAS_DE_EMPRESA.has(primeiro)) return null;
  }
  const primeiro = letras[0];
  const base = semAcento(primeiro).toLowerCase();
  if (primeiro.length < 3 || primeiro.length > 14) return null;
  if (!/[aeiou]/.test(base)) return null;
  if (/(.)\1\1/.test(base)) return null;
  if (/^[^aeiou]{5,}/.test(base)) return null;
  if (/[-']/.test(primeiro) && primeiro.length < 5) return null;
  return capitalizar(primeiro);
}

/** Só devolve o nome quando tem apenas letras (3 a 14); qualquer dígito ou símbolo vira null. */
export function nomeSoLetras(valor: string | null | undefined): string | null {
  const texto = (valor ?? "").trim();
  if (!/^\p{L}{3,14}$/u.test(texto)) return null;
  return capitalizar(texto);
}

/** Nome fantasia limpo ("MERCADO SOL LTDA" -> "Mercado Sol"); null se duvidoso. */
export function nomeFantasiaLimpo(valor: string | null | undefined): string | null {
  let texto = (valor ?? "").replace(/\s+/g, " ").trim();
  if (!texto || /\d{4,}/.test(texto)) return null;
  texto = texto
    .replace(/\b(ltda|eireli|epp|s\/?a|me|mei)\b\.?/gi, "")
    .replace(/\s+/g, " ")
    .trim();
  if (texto.length < 3 || texto.length > 40) return null;
  if (!/^[\p{L}0-9 '&.-]+$/u.test(texto)) return null;
  if (/(.)\1\1\1/.test(texto.toLowerCase())) return null;
  const maiuscula = texto === texto.toUpperCase();
  if (!maiuscula) return texto;
  return texto
    .split(" ")
    .map((palavra, i) =>
      i > 0 && ["DE", "DA", "DO", "DAS", "DOS", "E"].includes(palavra)
        ? palavra.toLowerCase()
        : capitalizar(palavra),
    )
    .join(" ");
}

const LUGAR_INVALIDO = new Set(["NAO INFORMADO", "NAO CONSTA", "SN", "S/N", "NULL", "NULO", "-"]);

function lugarLimpo(valor: string | null | undefined, minimo: number): string | null {
  const texto = (valor ?? "").replace(/\s+/g, " ").trim();
  if (texto.length < minimo || texto.length > 40) return null;
  if (LUGAR_INVALIDO.has(semAcento(texto).toUpperCase())) return null;
  if (!/^[\p{L}' -]+$/u.test(texto)) return null;
  return texto
    .split(" ")
    .map((palavra) =>
      ["DE", "DA", "DO", "DAS", "DOS", "E"].includes(palavra.toUpperCase())
        ? palavra.toLowerCase()
        : capitalizar(palavra),
    )
    .join(" ");
}

type Atividade = { ramo: string; negocio: string };

// CNAE (prefixo de 7, 5 ou 4 dígitos) em linguagem de gente. Mais específico vence.
const CNAE_ATIVIDADE: Array<[string, Atividade]> = [
  ["5611203", { ramo: "alimentação", negocio: "sua lanchonete" }],
  ["5611201", { ramo: "alimentação", negocio: "seu restaurante" }],
  ["5611204", { ramo: "alimentação", negocio: "seu bar" }],
  ["5611", { ramo: "alimentação", negocio: "seu restaurante" }],
  ["5612", { ramo: "alimentação", negocio: "seu bar" }],
  ["5620", { ramo: "marmitas e eventos", negocio: "seu serviço de comida" }],
  ["1091", { ramo: "padaria", negocio: "sua padaria" }],
  ["1092", { ramo: "doces e salgados", negocio: "sua confeitaria" }],
  ["4721", { ramo: "padaria e confeitaria", negocio: "sua padaria" }],
  ["9602", { ramo: "beleza e estética", negocio: "seu salão" }],
  ["9609", { ramo: "estética e bem-estar", negocio: "seu espaço de estética" }],
  ["4781", { ramo: "moda e roupas", negocio: "sua loja" }],
  ["1412", { ramo: "confecção de roupas", negocio: "sua confecção" }],
  ["1411", { ramo: "confecção de roupas", negocio: "sua confecção" }],
  ["4930", { ramo: "frete e transporte", negocio: "seu trabalho com frete" }],
  ["5320", { ramo: "entregas", negocio: "suas entregas" }],
  ["4921", { ramo: "transporte", negocio: "seu trabalho com transporte" }],
  ["4922", { ramo: "transporte", negocio: "seu trabalho com transporte" }],
  ["4923", { ramo: "transporte", negocio: "seu trabalho com transporte" }],
  ["4924", { ramo: "transporte", negocio: "seu trabalho com transporte" }],
  ["4929", { ramo: "transporte", negocio: "seu trabalho com transporte" }],
  ["7319", { ramo: "vendas", negocio: "suas vendas" }],
  ["8599", { ramo: "aulas e cursos", negocio: "suas aulas" }],
  ["8550", { ramo: "aulas e cursos", negocio: "suas aulas" }],
  ["8591", { ramo: "esporte e aulas", negocio: "suas aulas" }],
  ["8592", { ramo: "artes e aulas", negocio: "suas aulas" }],
  ["8593", { ramo: "idiomas e aulas", negocio: "suas aulas" }],
  ["4399", { ramo: "obras e reformas", negocio: "seu trabalho em obras" }],
  ["4321", { ramo: "instalação elétrica", negocio: "seu trabalho com elétrica" }],
  ["4330", { ramo: "pintura e acabamento", negocio: "seu trabalho com pintura" }],
  ["4120", { ramo: "construção", negocio: "suas obras" }],
  ["4322", { ramo: "instalação hidráulica", negocio: "seu trabalho com hidráulica" }],
  ["4789", { ramo: "vendas", negocio: "suas vendas" }],
  ["5229", { ramo: "entregas e logística", negocio: "seu trabalho com entregas" }],
  ["9313", { ramo: "treino e aulas", negocio: "seu trabalho com treino" }],
  ["4520", { ramo: "mecânica", negocio: "sua oficina" }],
  ["9700", { ramo: "serviços domésticos", negocio: "seu trabalho" }],
  ["4772", { ramo: "cosméticos", negocio: "sua loja" }],
  ["4712", { ramo: "mercadinho", negocio: "seu mercadinho" }],
  ["4711", { ramo: "mercadinho", negocio: "seu mercadinho" }],
  ["4729", { ramo: "mercearia", negocio: "sua mercearia" }],
  ["4723", { ramo: "bebidas", negocio: "seu comércio" }],
  ["9511", { ramo: "informática", negocio: "sua assistência" }],
  ["9521", { ramo: "reparos de eletrônicos", negocio: "sua assistência" }],
  ["9529", { ramo: "reparos", negocio: "seu trabalho com reparos" }],
  ["8130", { ramo: "jardinagem", negocio: "seu trabalho com jardinagem" }],
  ["7420", { ramo: "fotografia", negocio: "seu estúdio" }],
  ["3101", { ramo: "móveis", negocio: "sua marcenaria" }],
  ["4541", { ramo: "peças de moto", negocio: "sua loja" }],
  ["4743", { ramo: "material de construção", negocio: "sua loja" }],
  ["4744", { ramo: "material de construção", negocio: "sua loja" }],
];

export function atividadeDoCnae(cnae: string | null | undefined): Atividade | null {
  const digitos = (cnae ?? "").replace(/\D/g, "");
  if (digitos.length < 4) return null;
  const alvo = digitos.padEnd(7, "0");
  let melhor: [string, Atividade] | null = null;
  for (const entrada of CNAE_ATIVIDADE) {
    if (alvo.startsWith(entrada[0]) && (!melhor || entrada[0].length > melhor[0].length)) {
      melhor = entrada;
    }
  }
  return melhor ? melhor[1] : null;
}

/**
 * Segmento do lead: o prefixo de CNAE mais longo entre os segmentos ativos da mesma audiência
 * (MEI ou empresa). Sem correspondência, o genérico da audiência.
 */
export function segmentoDoLead(lead: LeadInput, defs: readonly SegmentoDef[]): Segmento {
  const audiencia = lead.mei ? "mei" : "b2b";
  const digitos = (lead.cnae ?? "").replace(/\D/g, "");
  let melhor: { slug: string; tamanho: number } | null = null;
  if (digitos.length >= 2) {
    for (const def of defs) {
      if (def.audiencia !== audiencia || def.ativo === false) continue;
      for (const prefixo of def.cnaes) {
        const limpo = prefixo.replace(/\D/g, "");
        if (limpo && digitos.startsWith(limpo) && (!melhor || limpo.length > melhor.tamanho)) {
          melhor = { slug: def.slug, tamanho: limpo.length };
        }
      }
    }
  }
  return melhor?.slug ?? (lead.mei ? SEGMENTO_GENERICO_MEI : SEGMENTO_GENERICO_B2B);
}

export type Fatos = {
  segmento: Segmento;
  audiencia: "mei" | "b2b";
  nome: string | null;
  fantasia: string | null;
  ramo: string | null;
  negocio: string | null;
  lugar: string | null;
  lugarTipo: "bairro" | "cidade" | null;
  anosTxt: string | null;
  anos: number | null;
  novo: boolean;
  aniversario: boolean;
  semana: string | null;
  momento: string;
  disponiveis: Set<FatoChave>;
};

function partesSaoPaulo(agora: Date): { hora: number; dia: number; mes: number; ano: number } {
  const partes = new Intl.DateTimeFormat("en-GB", {
    timeZone: "America/Sao_Paulo",
    hour: "2-digit",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    weekday: "short",
    hourCycle: "h23",
  }).formatToParts(agora);
  const pegar = (tipo: string) => partes.find((p) => p.type === tipo)?.value ?? "";
  const dias: Record<string, number> = { Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6 };
  return {
    hora: Number(pegar("hour")),
    dia: dias[pegar("weekday")] ?? 0,
    mes: Number(pegar("month")),
    ano: Number(pegar("year")),
  };
}

export function extrairFatos(
  lead: LeadInput,
  agora: Date,
  defs: readonly SegmentoDef[] = [],
): Fatos {
  const atividade = atividadeDoCnae(lead.cnae);
  const segmento = segmentoDoLead(lead, defs);
  // `primeiro_nome` presente (mesmo null) manda e nunca é recalculado; só a chave ausente recalcula.
  const nome =
    lead.primeiroNome !== undefined
      ? nomeSoLetras(lead.primeiroNome)
      : lead.mei
        ? nomeSoLetras(primeiroNomeMei(lead.razaoSocial))
        : null;
  const fantasia = nomeFantasiaLimpo(lead.nomeFantasia);
  const cidade = lugarLimpo(lead.cidade, 3);
  // O lugar vem só da cidade: a base não tem bairro e ele nunca entra na mensagem.
  const lugar = cidade ? `em ${cidade}` : null;
  const sp = partesSaoPaulo(agora);

  let anos: number | null = null;
  let novo = false;
  let aniversario = false;
  if (lead.dataAbertura) {
    const aberta = new Date(lead.dataAbertura);
    if (!Number.isNaN(aberta.getTime()) && aberta.getTime() <= agora.getTime()) {
      const anoAbertura = aberta.getUTCFullYear();
      const mesAbertura = aberta.getUTCMonth() + 1;
      if (anoAbertura >= 1950) {
        const diferenca = sp.ano - anoAbertura;
        if (diferenca === 0) novo = true;
        else if (diferenca >= 1 && diferenca <= 60) {
          anos = diferenca;
          aniversario = mesAbertura === sp.mes;
        }
      }
    }
  }
  const anosTxt = anos === null ? null : anos === 1 ? "1 ano" : `${anos} anos`;
  const momento = sp.hora < 12 ? "Bom dia" : sp.hora < 18 ? "Boa tarde" : "Boa noite";
  const semana = sp.dia === 1 ? "boa semana" : sp.dia === 5 ? "bom fim de semana" : null;

  const disponiveis = new Set<FatoChave>();
  if (atividade) disponiveis.add("atividade");
  if (lugar) disponiveis.add("lugar");
  if (anos !== null) disponiveis.add("tempo");
  if (novo) disponiveis.add("novo");
  if (aniversario) disponiveis.add("aniversario");
  if (fantasia) disponiveis.add("fantasia");
  if (semana) disponiveis.add("semana");
  if (lead.temIfood === true) disponiveis.add("ifood");

  return {
    segmento,
    audiencia: lead.mei ? "mei" : "b2b",
    nome,
    fantasia,
    ramo: atividade?.ramo ?? null,
    negocio: atividade?.negocio ?? null,
    lugar,
    lugarTipo: cidade ? "cidade" : null,
    anosTxt,
    anos,
    novo,
    aniversario,
    semana,
    momento,
    disponiveis,
  };
}

// ── Peças: escolha e montagem ────────────────────────────────────────────────────────────

const PESO_FATO: Record<FatoChave, number> = {
  aniversario: 16,
  fantasia: 6,
  atividade: 8,
  lugar: 4,
  tempo: 2,
  novo: 2,
  semana: 0,
  ifood: 10,
};

/** Quanto a peça aproveita do que existe sobre o lead (ordem: atividade > lugar > tempo; aniversário no mês). */
export function especificidade(peca: Peca, fatos: Fatos): number {
  let total = 0;
  for (const fato of peca.fatos) {
    total += PESO_FATO[fato];
    if (fato === "fantasia" && fatos.audiencia === "b2b") total += 14; // empresa: o nome vem primeiro
    if (fato === "lugar" && fatos.lugarTipo === "bairro") total += 1;
  }
  return total;
}

/**
 * Lista de variáveis PERMITIDAS nas mensagens (aprovada pelo dono): nome, momento, atividade,
 * lugar (só cidade), fantasia, semana e ifood. Fatos que dependem de data (tempo, novo,
 * aniversario) nunca entram, mesmo que o lead tenha `data_abertura`.
 */
export const FATOS_PROIBIDOS: ReadonlySet<FatoChave> = new Set(["tempo", "novo", "aniversario"]);
/** Detalhes da empresa: no máximo 1 por mensagem (nome, momento e semana ficam de fora). */
const FATOS_DETALHE: ReadonlySet<FatoChave> = new Set(["atividade", "lugar", "fantasia", "ifood"]);

export function pecaPermitida(peca: Peca): boolean {
  if (peca.fatos.some((fato) => FATOS_PROIBIDOS.has(fato))) return false;
  if (/\{anos_empresa\}/.test(peca.texto)) return false;
  return detalhesDasPecas([peca]).size <= 1; // uma peça já não pode juntar 2 detalhes
}

function detalhesDasPecas(pecas: Array<Peca | undefined>): Set<FatoChave> {
  const detalhes = new Set<FatoChave>();
  for (const peca of pecas) {
    if (!peca) continue;
    for (const fato of derivarFatos(peca.texto, peca.fatos)) {
      if (FATOS_DETALHE.has(fato)) detalhes.add(fato);
    }
  }
  return detalhes;
}

function genericoDe(lead: LeadInput): Segmento {
  return lead.mei ? SEGMENTO_GENERICO_MEI : SEGMENTO_GENERICO_B2B;
}

function atendeFatos(peca: Peca, fatos: Fatos): boolean {
  return peca.fatos.every((fato) => fatos.disponiveis.has(fato));
}

export type FormatoDef = {
  id: number;
  nome: string;
  /** Cada item é uma bolha (mensagem separada) ou um parágrafo, conforme `bolhasReais`. */
  estrutura: Array<Array<"S" | "I" | "G" | "P" | "O">>;
  bolhasReais?: boolean;
  umaLinha?: boolean;
  /** Só entra na campanha que força o formato (`formatosPermitidos`); fora do sorteio padrão. */
  soForcado?: boolean;
  /** Usa a identificação completa ("Aqui é a Eva, sou da ...") em vez da curta do fim. */
  identCompleta?: boolean;
  /** Gancho opcional (leve) logo depois da identificação, sem pergunta. */
  ganchoOpcional?: boolean;
  /** Nenhum dígito em nenhuma bolha. */
  semDigitos?: boolean;
};

export const FORMATOS: readonly FormatoDef[] = [
  { id: 1, nome: "Clássico", estrutura: [["S", "I"], ["G", "P"], ["O"]] },
  { id: 2, nome: "Pergunta primeiro", estrutura: [["S", "P"], ["I", "G"], ["O"]] },
  { id: 3, nome: "Fato primeiro", estrutura: [["S", "G"], ["I", "P"], ["O"]] },
  { id: 4, nome: "Uma linha só", estrutura: [["S", "I", "G", "P", "O"]], umaLinha: true },
  {
    id: 5,
    nome: "Duas bolhas",
    estrutura: [
      ["S", "I"],
      ["G", "P", "O"],
    ],
    bolhasReais: true,
  },
  {
    id: 6,
    nome: "Identificação no fim",
    estrutura: [
      ["S", "G", "P"],
      ["I", "O"],
    ],
  },
  { id: 7, nome: "Fato, pergunta, depois quem fala", estrutura: [["S", "G"], ["P"], ["I", "O"]] },
  {
    id: FORMATO_SAUDACAO_EVA,
    nome: "Saudação, depois quem fala",
    estrutura: [["S"], ["I", "O"]],
    bolhasReais: true,
    soForcado: true,
    identCompleta: true,
    ganchoOpcional: true,
    semDigitos: true,
  },
];

const EMOJIS = ["🙂", "😊", "👋", "🙌"];

const IDENT: readonly string[] = [
  "Aqui é a Eva, da {marca}.",
  "Sou a Eva, da {marca}.",
  "Eva aqui, da {marca}.",
  "Meu nome é Eva, sou da {marca}.",
];
const IDENT_FIM: readonly string[] = ["Eva, da {marca}.", "Eva ({marca})."];

const IDENT_SAUDACAO_EVA: readonly string[] = [
  "Aqui é a Eva, sou da {marca}.",
  "Aqui é a Eva, da {marca}.",
  "Sou a Eva, da {marca}.",
  "Eva aqui, da {marca}.",
  "Meu nome é Eva, sou da {marca}.",
  "Me chamo Eva, sou da {marca}.",
  "Aqui é a Eva, falo pela {marca}.",
  "Aqui é a Eva, da equipe da {marca}.",
];

function identsDaMarca(modelos: readonly string[], marca: Marca): string[] {
  return modelos.map((m) => m.replace("{marca}", MARCAS[marca]));
}

const RODAPES_SAIR_CURTOS: readonly string[] = [
  "Se não quiser receber, responda SAIR.",
  "Para não receber mais, responda SAIR.",
  "Quer parar de receber? Responda SAIR.",
  "Para sair, responda SAIR.",
];

export const RODAPES_SAIR: readonly string[] = [
  "Para não receber mais, responda SAIR.",
  "Se preferir não receber, é só responder SAIR.",
  "Não quer receber? Responda SAIR.",
  "Para sair da lista, responda SAIR.",
  "Se não for o momento, responda SAIR e eu paro de escrever.",
  "Quer parar de receber? É só responder SAIR.",
];

const SINONIMOS: Array<[RegExp, string[]]> = [
  [/\bVi que\b/g, ["Vi que", "Notei que", "Reparei que"]],
  [/\brapidinho\b/g, ["rapidinho", "bem rápido"]],
  [/\bpor aí\b/g, ["por aí", "por aí mesmo"]],
];

/** Expande [a|b|c] (sem aninhar) escolhendo uma opção por grupo. */
export function expandirOpcoes(texto: string, random: Random): string {
  return texto.replace(/\x5B([^\x5B\x5D]*\|[^\x5B\x5D]*)\x5D/g, (_, grupo: string) =>
    sortear(grupo.split("|"), random),
  );
}

/** Variáveis que o editor insere por botão. Os valores são montados só com dado confiável. */
export const VARIAVEIS = [
  { chave: "primeiro_nome", rotulo: "Primeiro nome", exemplo: "Maria" },
  { chave: "atividade", rotulo: "Atividade", exemplo: "beleza e estética" },
  { chave: "negocio", rotulo: "Negócio (com artigo)", exemplo: "seu salão" },
  { chave: "bairro_ou_cidade", rotulo: "Bairro ou cidade", exemplo: "no bairro Batel" },
  { chave: "anos_empresa", rotulo: "Anos de empresa", exemplo: "3 anos" },
  { chave: "saudacao_hora", rotulo: "Bom dia / boa tarde", exemplo: "Bom dia" },
  { chave: "semana", rotulo: "Boa semana / bom fim de semana", exemplo: "boa semana" },
  { chave: "fantasia", rotulo: "Nome fantasia", exemplo: "Mercado Sol" },
] as const;

export type VariavelChave = (typeof VARIAVEIS)[number]["chave"];
type Valores = Record<VariavelChave, string>;

/** Fatos que uma peça exige, derivados das variáveis do texto (o editor soma aniversário/novo). */
export function derivarFatos(texto: string, extras: FatoChave[] = []): FatoChave[] {
  const fatos = new Set<FatoChave>(extras);
  if (/\{(atividade|negocio)\}/.test(texto)) fatos.add("atividade");
  if (/\{bairro_ou_cidade\}/.test(texto)) fatos.add("lugar");
  if (/\{anos_empresa\}/.test(texto) && !fatos.has("aniversario")) fatos.add("tempo");
  if (/\{fantasia\}/.test(texto)) fatos.add("fantasia");
  if (/\{semana\}/.test(texto)) fatos.add("semana");
  return [...fatos];
}

function valoresDosFatos(fatos: Fatos, mascarar: boolean): Valores {
  if (mascarar) {
    return {
      primeiro_nome: "",
      atividade: "§",
      negocio: "§",
      bairro_ou_cidade: "§",
      anos_empresa: "§",
      saudacao_hora: "§",
      semana: "§",
      fantasia: "§",
    };
  }
  return {
    primeiro_nome: fatos.nome ?? "",
    atividade: fatos.ramo ?? "",
    negocio: fatos.negocio ?? "",
    bairro_ou_cidade: fatos.lugar ?? "",
    anos_empresa: fatos.anosTxt ?? "",
    saudacao_hora: fatos.momento,
    semana: fatos.semana ?? "",
    fantasia: fatos.fantasia ?? "",
  };
}

/** Sem nome, "Oi, {primeiro_nome}!" vira "Oi!" (a vírgula ou o espaço antes vai junto). */
function preencher(texto: string, valores: Valores): string {
  const semNome = valores.primeiro_nome === "";
  const base = semNome ? texto.replace(/[,\s]*\{primeiro_nome\}/g, "") : texto;
  return base.replace(/\{(\w+)\}/g, (_, chave: string) =>
    chave in valores ? valores[chave as VariavelChave] : `{${chave}}`,
  );
}

function arrumar(texto: string): string {
  return texto
    .replace(/\s+([,.!?])/g, "$1")
    .replace(/ {2,}/g, " ")
    .replace(/([.!?])\s*\./g, "$1")
    .trim();
}

function primeiraMaiuscula(texto: string): string {
  return texto.charAt(0).toLocaleUpperCase("pt-BR") + texto.slice(1);
}

function fecharFrase(texto: string): string {
  const limpo = texto.trim();
  if (!limpo) return limpo;
  return /[.!?…]$/.test(limpo) ? limpo : `${limpo}.`;
}

// ── Parecença (simhash do "molde") ───────────────────────────────────────────────────────

function normalizarParaMolde(texto: string): string[] {
  return semAcento(texto.toLowerCase())
    .replace(/[^a-z0-9§ ]+/g, " ")
    .split(/\s+/)
    .filter(Boolean);
}

const FNV_OFFSET = 0xcbf29ce484222325n;
const FNV_PRIME = 0x100000001b3n;
const MASK64 = 0xffffffffffffffffn;

function fnv64(texto: string): bigint {
  let h = FNV_OFFSET;
  for (let i = 0; i < texto.length; i++) {
    h ^= BigInt(texto.charCodeAt(i));
    h = (h * FNV_PRIME) & MASK64;
  }
  // mistura final para espalhar bits
  h ^= h >> 33n;
  h = (h * 0xff51afd7ed558ccdn) & MASK64;
  h ^= h >> 33n;
  return h;
}

/** Simhash de 64 bits sobre shingles de 3 palavras. Textos parecidos têm distância pequena. */
export function simhash(texto: string): string {
  const palavras = normalizarParaMolde(texto);
  const shingles: string[] = [];
  if (palavras.length < 3) shingles.push(palavras.join(" "));
  for (let i = 0; i + 3 <= palavras.length; i++) shingles.push(palavras.slice(i, i + 3).join(" "));
  const soma = new Array<number>(64).fill(0);
  for (const shingle of shingles) {
    const h = fnv64(shingle);
    for (let bit = 0; bit < 64; bit++) soma[bit] += (h >> BigInt(bit)) & 1n ? 1 : -1;
  }
  let resultado = 0n;
  for (let bit = 0; bit < 64; bit++) if (soma[bit] > 0) resultado |= 1n << BigInt(bit);
  return resultado.toString(16).padStart(16, "0");
}

export function distanciaSimhash(a: string, b: string): number {
  let x = BigInt(`0x${a}`) ^ BigInt(`0x${b}`);
  let total = 0;
  while (x > 0n) {
    total += Number(x & 1n);
    x >>= 1n;
  }
  return total;
}

// ── Conformidade ─────────────────────────────────────────────────────────────────────────

const RE_LINK = /(https?:|www\.|\b[a-z0-9-]+\.(com|net|org|br|app|io|me)\b|bit\.ly|wa\.me)/i;
const RE_PRECO = /(r\s?\$|\breais\b|\breal\b|\bpor m[eê]s\b|\d+[.,]\d{2}\b|\bpix\b|\bboleto\b)/i;
const RE_PROMESSA =
  /(gr[aá]tis|gratuit|de gra[cç]a|sem custo|promo[cç][aã]o|desconto|oferta|garant|100\s?%|ganhe|ganhar dinheiro|clique|urgente|[uú]ltima chance|imperd[ií]vel|aproveite|cashback|renda extra|lucro)/i;
const RE_PROMESSA_POS =
  /(garant|100\s?%|ganhe|ganhar dinheiro|urgente|[uú]ltima chance|imperd[ií]vel|renda extra|lucro)/i;
const RE_GENERICO = /(prezad[oa]|caro cliente|cara cliente|senhor\(a\))/i;

export const PALAVRAS_PROIBIDAS_TEXTO =
  "link, preço, grátis, promoção, desconto, oferta, garantia, 100%, clique, urgente, renda extra, lucro";

export type Conformidade = { ok: boolean; problemas: string[] };

/** Filtro automático, sem IA. A abertura é a mais rígida; a resposta só barra promessa. */
export function verificarConformidade(
  texto: string,
  opcoes: {
    etapa?: Etapa;
    mei?: boolean;
    maxChars?: number;
    marca?: Marca;
    /** Abertura em 2 bolhas: sem gancho nem pergunta obrigatórios e sem nenhum dígito. */
    aberturaCurta?: boolean;
  } = {},
): Conformidade {
  const etapa = opcoes.etapa ?? "abertura";
  const maxChars = opcoes.maxChars ?? CONFIG_PADRAO.maxChars;
  const problemas: string[] = [];
  const corpo = texto.trim();
  if (!corpo) return { ok: false, problemas: ["vazio"] };
  if (corpo.length > maxChars) problemas.push("longo");
  if (/[{}\x5B\x5D§]/.test(corpo)) problemas.push("marcador_sobrando");
  if (RE_GENERICO.test(corpo)) problemas.push("tratamento_generico");
  if (RE_LINK.test(corpo)) problemas.push("link");
  if (RE_PRECO.test(corpo)) problemas.push("preco");
  if (/ {2,}/.test(corpo)) problemas.push("espaco_duplo");
  if ((corpo.match(/\p{Extended_Pictographic}/gu) ?? []).length > 1) problemas.push("emoji_demais");
  if (opcoes.mei === true && /(colaborador|funcion[aá]rio|\bnr-?1\b)/i.test(corpo)) {
    problemas.push("fala_de_empresa_para_mei");
  }
  if (opcoes.mei === false && /(fam[ií]lia|dependente)/i.test(corpo)) {
    problemas.push("fala_de_familia_para_empresa");
  }
  if (etapa === "abertura") {
    if (!new RegExp(MARCAS[opcoes.marca ?? "mobimedical"], "i").test(corpo)) {
      problemas.push("sem_identificacao_empresa");
    }
    if (/\d/.test(corpo)) problemas.push("digito_na_abertura");
    if (!/\beva\b/i.test(corpo)) problemas.push("sem_identificacao_eva");
    if (!/\bsair\b/i.test(corpo)) problemas.push("sem_sair");
    if (RE_PROMESSA.test(corpo)) problemas.push("promessa_ou_gatilho");
    const perguntas = (corpo.match(/\?/g) ?? []).length;
    if (opcoes.aberturaCurta) {
      if (perguntas > 1) problemas.push("perguntas_fora_de_0_a_1");
    } else if (perguntas < 1 || perguntas > 2) problemas.push("perguntas_fora_de_1_a_2");
  } else if (RE_PROMESSA_POS.test(corpo)) {
    problemas.push("promessa_ou_gatilho");
  }
  return { ok: problemas.length === 0, problemas };
}

// ── Registro reprodutível e montagem ─────────────────────────────────────────────────────

export type Selecao = {
  formato: number;
  emoji: boolean;
  quebra: boolean;
  saudacaoId: string;
  ganchoId: string | null;
  perguntaId: string | null;
  beneficioId: string | null;
  marca?: Marca;
};

export type RegistroComposicao = Selecao & {
  seed: string;
  tentativa: number;
  etapa: Etapa;
  followupAposHoras?: 24 | 72;
  agora: string;
};

export type Composicao = {
  ok: true;
  texto: string;
  bolhas: string[];
  segmento: Segmento;
  formato: number;
  emoji: boolean;
  quebra: boolean;
  pecaIds: string[];
  fatosUsados: FatoChave[];
  nomeUsado: boolean;
  simhash: string;
  registro: RegistroComposicao;
};

export type ComposicaoFalha = {
  ok: false;
  motivo: "sem_pecas" | "nao_conforme" | "muito_parecida";
  detalhe: string[];
};

function montar(
  selecao: Selecao,
  pecas: Map<string, Peca>,
  fatos: Fatos,
  seed: string,
  tentativa: number,
  etapa: Etapa,
  mascarar: boolean,
): { texto: string; bolhas: string[]; fatosUsados: FatoChave[] } {
  const random = criarRandom(`${seed}#${tentativa}#render`);
  const valores = valoresDosFatos(fatos, mascarar);
  const renderPeca = (id: string | null): string => {
    if (!id) return "";
    const peca = pecas.get(id);
    if (!peca) return "";
    let texto = expandirOpcoes(peca.texto, random);
    for (const [padrao, opcoes] of SINONIMOS) {
      texto = texto.replace(padrao, () => sortear(opcoes, random));
    }
    return arrumar(preencher(texto, valores));
  };

  const fatosUsados = new Set<FatoChave>();
  for (const id of [
    selecao.saudacaoId,
    selecao.ganchoId,
    selecao.perguntaId,
    selecao.beneficioId,
  ]) {
    const peca = id ? pecas.get(id) : undefined;
    if (peca) for (const fato of peca.fatos) fatosUsados.add(fato);
  }

  if (etapa === "pos_resposta") {
    const beneficio = fecharFrase(renderPeca(selecao.beneficioId));
    const pergunta = renderPeca(selecao.perguntaId);
    const bolhas = [[beneficio, pergunta].filter(Boolean).join(" ")];
    return { texto: bolhas.join("\n\n"), bolhas, fatosUsados: [...fatosUsados] };
  }

  const formato = FORMATOS.find((f) => f.id === selecao.formato) ?? FORMATOS[0];
  let saudacao = renderPeca(selecao.saudacaoId);
  if (selecao.emoji) saudacao = `${saudacao} ${sortear(EMOJIS, random)}`;
  const marca = selecao.marca ?? "mobimedical";
  const identificacaoNoFim =
    !formato.identCompleta && formato.estrutura.some((bloco) => bloco[0] === "I");
  const ident = formato.identCompleta
    ? sortear(identsDaMarca(IDENT_SAUDACAO_EVA, marca), random)
    : sortear(identsDaMarca(identificacaoNoFim ? IDENT_FIM : IDENT, marca), random);
  const gancho = fecharFrase(primeiraMaiuscula(renderPeca(selecao.ganchoId)));
  const pergunta = primeiraMaiuscula(renderPeca(selecao.perguntaId));
  const sair = sortear([...(formato.identCompleta ? RODAPES_SAIR_CURTOS : RODAPES_SAIR)], random);
  const parte = { S: saudacao, I: ident, G: gancho, P: pergunta, O: sair } as const;

  const blocos = formato.estrutura
    .map((bloco) =>
      (formato.ganchoOpcional && bloco[0] === "I" ? ["I", "G", ...bloco.slice(1)] : bloco)
        .map((chave) => parte[chave as keyof typeof parte])
        .filter(Boolean)
        .join(" "),
    )
    .filter(Boolean);
  const separador = formato.umaLinha || !selecao.quebra ? " " : "\n\n";
  if (formato.bolhasReais) {
    return { texto: blocos.join("\n\n"), bolhas: blocos, fatosUsados: [...fatosUsados] };
  }
  const texto = blocos.join(separador);
  return { texto, bolhas: [texto], fatosUsados: [...fatosUsados] };
}

/** Recria exatamente o texto de um envio a partir do registro (auditoria e LGPD). */
export function reproduzirMensagem(
  registro: RegistroComposicao,
  lead: LeadInput,
  pecas: Peca[],
  segmentos: readonly SegmentoDef[] = [],
): { texto: string; bolhas: string[] } {
  const fatos = extrairFatos(lead, new Date(registro.agora), segmentos);
  const mapa = new Map(pecas.map((peca) => [peca.id, peca]));
  const { texto, bolhas } = montar(
    registro,
    mapa,
    fatos,
    registro.seed,
    registro.tentativa,
    registro.etapa,
    false,
  );
  return { texto, bolhas };
}

/** Seed por lead: campanha + contato. Estável, sem dado pessoal. */
export function seedDoLead(campanhaId: string, contatoId: string): string {
  return `${campanhaId}:${contatoId}`;
}

export type ComposeInput = {
  lead: LeadInput;
  agora: Date;
  seed: string;
  etapa?: Etapa;
  followupAposHoras?: 24 | 72;
  pecas: Peca[];
  segmentos?: readonly SegmentoDef[];
  chip?: { id: string; fracao?: number } | null;
  marca?: Marca;
  estado?: Partial<EstadoEnvio>;
  config?: Partial<ConfigCompositor>;
};

function formatosDoChip(chipId: string | null, forcados: number[] | null): FormatoDef[] {
  if (forcados && forcados.length > 0) {
    const escolhidos = FORMATOS.filter((f) => forcados.includes(f.id));
    if (escolhidos.length > 0) return escolhidos;
  }
  const normais = FORMATOS.filter((f) => !f.soForcado);
  if (!chipId) return [...normais];
  // 5 dos 7 formatos por chip: os dois com menor hash ficam de fora.
  const ordenados = [...normais].sort(
    (a, b) => hash01(`${chipId}|f${a.id}`) - hash01(`${chipId}|f${b.id}`),
  );
  return ordenados.slice(2);
}

export function chipUsaPeca(chipId: string, pecaId: string, fracao: number): boolean {
  return hash01(`${chipId}|${pecaId}`) < fracao;
}

function chipGostaDeEmoji(chipId: string | null): number {
  if (!chipId) return 0.3;
  return 0.1 + hash01(`${chipId}|emoji`) * 0.5;
}

const FATOS_GANCHO_LEVE: ReadonlySet<FatoChave> = new Set([
  "atividade",
  "lugar",
  "fantasia",
  "ifood",
]);

/** Gancho leve do formato 8: 1 detalhe da empresa, curto, sem pergunta, sem tempo/ano. */
export function ganchoLeve(peca: Peca): boolean {
  return (
    peca.fatos.length > 0 &&
    peca.fatos.every((fato) => FATOS_GANCHO_LEVE.has(fato)) &&
    peca.texto.length <= 90 &&
    !/[?\d]/.test(peca.texto)
  );
}

/**
 * Escolhe as peças e monta a mensagem. Sem IA. Devolve falha quando nenhuma tentativa passa
 * no filtro de conformidade e na trava de parecença; quem chama usa então o texto do disparo
 * comum (S5) em vez de enviar algo repetido.
 */
export function comporMensagem(input: ComposeInput): Composicao | ComposicaoFalha {
  const config = { ...CONFIG_PADRAO, ...(input.config ?? {}) };
  const etapa = input.etapa ?? "abertura";
  const fatos = extrairFatos(input.lead, input.agora, input.segmentos ?? []);
  const estado: EstadoEnvio = {
    usoHoje: {},
    volumeDia: 0,
    recentesChip: [],
    recentesGeral: [],
    ...(input.estado ?? {}),
  };
  const chipId = input.chip?.id ?? null;
  const fracaoChip = input.chip?.fracao ?? config.fracaoChip;
  const teto = Math.max(config.tetoMinimo, Math.ceil(config.tetoPct * estado.volumeDia));

  const aprovadas = input.pecas.filter(
    (peca) =>
      pecaPermitida(peca) &&
      peca.etapa === etapa &&
      (etapa !== "followup" || peca.followupAposHoras === input.followupAposHoras) &&
      (peca.segmento === fatos.segmento || peca.segmento === genericoDe(input.lead)),
  );
  const mapa = new Map(input.pecas.map((peca) => [peca.id, peca]));
  const porParte = (parte: Parte) =>
    aprovadas.filter((peca) => peca.parte === parte && atendeFatos(peca, fatos));

  const usoDe = (peca: Peca) => estado.usoHoje[peca.id] ?? 0;

  const escolher = (
    parte: Parte,
    random: Random,
    usarEspecificidade: boolean,
    filtro?: (peca: Peca) => boolean,
  ): Peca | null => {
    const candidatas = filtro ? porParte(parte).filter(filtro) : porParte(parte);
    if (candidatas.length === 0) return null;
    const ordem = usarEspecificidade
      ? [...new Set(candidatas.map((peca) => especificidade(peca, fatos)))].sort((a, b) => b - a)
      : [0];
    for (const nivel of ordem) {
      const grupo = usarEspecificidade
        ? candidatas.filter((peca) => especificidade(peca, fatos) === nivel)
        : candidatas;
      const abaixoDoTeto = grupo.filter((peca) => usoDe(peca) < teto);
      if (abaixoDoTeto.length === 0) continue;
      const doChip = chipId
        ? abaixoDoTeto.filter((peca) => chipUsaPeca(chipId, peca.id, fracaoChip))
        : abaixoDoTeto;
      const base = doChip.length > 0 ? doChip : abaixoDoTeto;
      return sortearPonderado(
        base,
        (peca) => (peca.peso ?? 1) * Math.max(0.1, 1 - usoDe(peca) / teto),
        random,
      );
    }
    // Todas no teto: usa a menos usada, para nunca travar o envio.
    return [...candidatas].sort((a, b) => usoDe(a) - usoDe(b))[0];
  };

  const formatosPermitidos = formatosDoChip(chipId, config.formatosPermitidos);
  const marca = input.marca ?? "mobimedical";
  const ultimosFormatos = estado.recentesChip.slice(0, 2).map((recente) => recente.formato);
  const repetiuDuas = ultimosFormatos.length === 2 && ultimosFormatos[0] === ultimosFormatos[1];

  let melhorFalha: ComposicaoFalha = { ok: false, motivo: "sem_pecas", detalhe: [] };
  for (let tentativa = 0; tentativa < config.tentativas; tentativa++) {
    const random = criarRandom(`${input.seed}#${tentativa}#sel`);
    let formato = sortear(formatosPermitidos, random);
    if (repetiuDuas && formato.id === ultimosFormatos[0]) {
      const outros = formatosPermitidos.filter((f) => f.id !== formato.id);
      if (outros.length > 0) formato = sortear(outros, random);
    }

    let selecao: Selecao;
    if (etapa === "pos_resposta") {
      const beneficio = escolher("beneficio", random, false);
      const pergunta = escolher("pergunta", random, false);
      if (!beneficio) return { ok: false, motivo: "sem_pecas", detalhe: ["beneficio"] };
      selecao = {
        formato: 0,
        emoji: false,
        quebra: false,
        saudacaoId: "",
        ganchoId: null,
        perguntaId: pergunta?.id ?? null,
        beneficioId: beneficio.id,
        marca,
      };
    } else if (formato.ganchoOpcional) {
      // Formato 8: saudação + (quem fala, gancho leve opcional, SAIR). Sem pergunta.
      const saudacao = escolher("saudacao", random, false);
      if (!saudacao) return { ok: false, motivo: "sem_pecas", detalhe: ["saudacao"] };
      // Lead genérico (sem dados de empresa): só saudação, Eva + marca e SAIR, sem gancho.
      const quer = !input.lead.generico && random() < 0.5;
      const gancho = quer ? escolher("gancho", random, true, ganchoLeve) : null;
      selecao = {
        formato: formato.id,
        emoji: random() < chipGostaDeEmoji(chipId),
        quebra: false,
        saudacaoId: saudacao.id,
        ganchoId: gancho?.id ?? null,
        perguntaId: null,
        beneficioId: null,
        marca,
      };
    } else {
      // O gancho define o único detalhe da empresa; saudação e pergunta não trazem outro.
      const gancho = escolher("gancho", random, true);
      const detalheGancho = detalhesDasPecas([gancho ?? undefined]);
      const semOutroDetalhe = (peca: Peca) => {
        const d = detalhesDasPecas([peca]);
        return [...d].every((fato) => detalheGancho.has(fato));
      };
      const saudacao = escolher("saudacao", random, false, semOutroDetalhe);
      const pergunta = escolher("pergunta", random, false, semOutroDetalhe);
      const faltando = [
        !saudacao && "saudacao",
        !gancho && "gancho",
        !pergunta && "pergunta",
      ].filter(Boolean) as string[];
      if (faltando.length > 0) return { ok: false, motivo: "sem_pecas", detalhe: faltando };
      selecao = {
        formato: formato.id,
        emoji: random() < chipGostaDeEmoji(chipId),
        quebra: random() < 0.6,
        saudacaoId: saudacao!.id,
        ganchoId: gancho!.id,
        perguntaId: pergunta!.id,
        beneficioId: null,
        marca,
      };
    }

    if (
      etapa === "abertura" &&
      detalhesDasPecas(
        [selecao.saudacaoId, selecao.ganchoId, selecao.perguntaId, selecao.beneficioId].map((id) =>
          id ? mapa.get(id) : undefined,
        ),
      ).size > 1
    ) {
      melhorFalha = { ok: false, motivo: "nao_conforme", detalhe: ["mais_de_um_detalhe"] };
      continue;
    }

    const real = montar(selecao, mapa, fatos, input.seed, tentativa, etapa, false);
    const formatoDef = FORMATOS.find((f) => f.id === selecao.formato);
    const aberturaCurta = etapa === "abertura" && formatoDef?.semDigitos === true;
    const conformidade = verificarConformidade(real.texto, {
      etapa,
      mei: input.lead.mei,
      maxChars: config.maxChars,
      marca,
      aberturaCurta,
    });
    if (aberturaCurta && real.bolhas.length !== 2) conformidade.problemas.push("bolhas_fora_de_2");
    if (aberturaCurta && conformidade.problemas.length > 0) conformidade.ok = false;
    if (!conformidade.ok) {
      melhorFalha = { ok: false, motivo: "nao_conforme", detalhe: conformidade.problemas };
      continue;
    }

    const molde = montar(selecao, mapa, fatos, input.seed, tentativa, etapa, true);
    const assinatura = simhash(molde.texto);
    // Formato 8: a bolha 2 é igual por desenho; a variação vem das ~40 saudações e do teto por peça.
    if (etapa === "abertura" && !aberturaCurta) {
      const parecidaChip = estado.recentesChip.some(
        (recente) => distanciaSimhash(recente.simhash, assinatura) <= config.distanciaMinChip,
      );
      const parecidaGeral = estado.recentesGeral.some(
        (recente) => distanciaSimhash(recente.simhash, assinatura) <= config.distanciaMinGeral,
      );
      if (parecidaChip || parecidaGeral) {
        melhorFalha = {
          ok: false,
          motivo: "muito_parecida",
          detalhe: [parecidaChip ? "chip" : "geral"],
        };
        continue;
      }
    }

    const pecaIds = [
      selecao.saudacaoId,
      selecao.ganchoId,
      selecao.perguntaId,
      selecao.beneficioId,
    ].filter((id): id is string => Boolean(id));
    return {
      ok: true,
      texto: real.texto,
      bolhas: real.bolhas,
      segmento: fatos.segmento,
      formato: selecao.formato,
      emoji: selecao.emoji,
      quebra: selecao.quebra,
      pecaIds,
      fatosUsados: real.fatosUsados,
      nomeUsado:
        Boolean(fatos.nome) &&
        /\{primeiro_nome\}/.test(pecaIds.map((id) => mapa.get(id)?.texto ?? "").join(" ")),
      simhash: assinatura,
      registro: {
        ...selecao,
        seed: input.seed,
        tentativa,
        etapa,
        ...(etapa === "followup" ? { followupAposHoras: input.followupAposHoras } : {}),
        agora: input.agora.toISOString(),
      },
    };
  }
  return melhorFalha;
}

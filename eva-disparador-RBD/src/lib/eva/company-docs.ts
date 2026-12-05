// Company documentation (docs/empresa) bundled into the app so the C-Level
// area can read it without leaving the CRM. The Markdown files are the source
// of truth; this module only lists them in reading order.
import indexMarkdown from "../../../docs/empresa/README.md?raw";
import visaoGeral from "../../../docs/empresa/visao-geral.md?raw";
import produtosEPrecos from "../../../docs/empresa/produtos-e-precos.md?raw";
import regrasComerciais from "../../../docs/empresa/regras-comerciais.md?raw";
import parecerArrependimento from "../../../docs/empresa/parecer-arrependimento-7-dias.md?raw";
import comissoesEFranquia from "../../../docs/empresa/comissoes-e-franquia.md?raw";
import fluxos from "../../../docs/empresa/fluxos.md?raw";
import operacaoDiaria from "../../../docs/empresa/operacao-diaria.md?raw";
import financeiro from "../../../docs/empresa/financeiro.md?raw";
import tecnologia from "../../../docs/empresa/tecnologia.md?raw";
import bancosDeDados from "../../../docs/empresa/bancos-de-dados.md?raw";
import homologacao from "../../../docs/empresa/homologacao.md?raw";
import reconciliacaoMigrations from "../../../docs/empresa/reconciliacao-migrations.md?raw";
import academyIntegracao from "../../../docs/empresa/academy-integracao.md?raw";
import auditoriaBanco20261023 from "../../../docs/empresa/auditoria-banco-20261023.md?raw";
import segurancaELgpd from "../../../docs/empresa/seguranca-e-lgpd.md?raw";
import glossario from "../../../docs/empresa/glossario.md?raw";
import contatosEFornecedores from "../../../docs/empresa/contatos-e-fornecedores.md?raw";
import integracoes from "../../../docs/empresa/integracoes.md?raw";
import metaAds from "../../../docs/empresa/meta-ads.md?raw";
import releaseManha20261022 from "../../../docs/empresa/release-manha-20261022.md?raw";
import cruzeiroLifePendencias from "../../../docs/empresa/cruzeiro-life-pendencias.md?raw";
import statusDoCliente from "../../../docs/empresa/status-do-cliente.md?raw";
import donoEMeioDoLead from "../../../docs/empresa/dono-e-meio-do-lead.md?raw";
import captacaoPorAnuncio from "../../../docs/empresa/captacao-por-anuncio.md?raw";
import cadastroEvaLsx from "../../../docs/empresa/cadastro-eva-lsx.md?raw";

export type CompanyDoc = {
  /** URL segment and file name without `.md`. */
  slug: string;
  title: string;
  summary: string;
  markdown: string;
};

export const COMPANY_DOCS_PATH = "/documentacao";
export const COMPANY_DOCS_GITHUB_URL =
  "https://github.com/YattaTecnologiaTI/eva-disparador/tree/main/docs/empresa";

export const COMPANY_DOCS: readonly CompanyDoc[] = [
  {
    slug: "README",
    title: "Índice",
    summary: "Por onde começar e como manter esta documentação.",
    markdown: indexMarkdown,
  },
  {
    slug: "visao-geral",
    title: "Visão geral",
    summary: "Grupo Yatta, empresas, produtos e a missão da Eva.",
    markdown: visaoGeral,
  },
  {
    slug: "produtos-e-precos",
    title: "Produtos e preços",
    summary: "Planos, valores, o que o cliente recebe e a cortesia da equipe.",
    markdown: produtosEPrecos,
  },
  {
    slug: "regras-comerciais",
    title: "Regras comerciais",
    summary: "Fidelidade, multa, arrependimento, cancelamento e pós-pago.",
    markdown: regrasComerciais,
  },
  {
    slug: "parecer-arrependimento-7-dias",
    title: "Parecer: arrependimento de 7 dias",
    summary: "O que o sistema faz na desistência, o risco e as opções, para o advogado.",
    markdown: parecerArrependimento,
  },
  {
    slug: "status-do-cliente",
    title: "Status do cliente",
    summary: "Degustação, cortesia, pagante, dependente, inadimplente, suspenso e cancelado.",
    markdown: statusDoCliente,
  },
  {
    slug: "dono-e-meio-do-lead",
    title: "Dono e meio do lead",
    summary: "Canais de origem, Eva ou vendedor, repasse à franquia, comissão e centro de custo.",
    markdown: donoEMeioDoLead,
  },
  {
    slug: "captacao-por-anuncio",
    title: "Captação por anúncio, landing page e site",
    summary: "Do anúncio ao pagamento, como a Eva aborda o lead e o retorno por campanha.",
    markdown: captacaoPorAnuncio,
  },
  {
    slug: "cadastro-eva-lsx",
    title: "Cadastro da Eva na LSX",
    summary: "A Eva como fonte: nome, e-mail, telefone e status espelhados na LSX.",
    markdown: cadastroEvaLsx,
  },
  {
    slug: "comissoes-e-franquia",
    title: "Comissões e franquia",
    summary: "Comissão MEI e CLT, participação de 30% da franquia, exemplos.",
    markdown: comissoesEFranquia,
  },
  {
    slug: "fluxos",
    title: "Fluxos",
    summary: "Do lead ao pagamento e à ativação; B2B, cancelamento e chips.",
    markdown: fluxos,
  },
  {
    slug: "operacao-diaria",
    title: "Operação diária",
    summary: "O que conferir todo dia e os passo a passos da operação.",
    markdown: operacaoDiaria,
  },
  {
    slug: "financeiro",
    title: "Financeiro",
    summary: "Como o dinheiro anda, referências, conciliação e relatórios.",
    markdown: financeiro,
  },
  {
    slug: "tecnologia",
    title: "Tecnologia",
    summary: "Arquitetura, ambientes, releases, segredos, backups e acessos.",
    markdown: tecnologia,
  },
  {
    slug: "bancos-de-dados",
    title: "Bancos de dados",
    summary: "Projetos Supabase e bancos da VPS, custos e capacidade para 60 mil clientes.",
    markdown: bancosDeDados,
  },
  {
    slug: "homologacao",
    title: "Homologação",
    summary:
      "Banco único de homologação com dados fictícios: montar, publicar, entrar e desativar.",
    markdown: homologacao,
  },
  {
    slug: "reconciliacao-migrations",
    title: "Reconciliação de migrations",
    summary: "O que difere entre o histórico de migrations do repo e o da produção.",
    markdown: reconciliacaoMigrations,
  },
  {
    slug: "academy-integracao",
    title: "Academy",
    summary: "Academy como produto da EVA: o que existe, como unificar e vender por tenant.",
    markdown: academyIntegracao,
  },
  {
    slug: "auditoria-banco-20261023",
    title: "Auditoria do banco (23/10)",
    summary:
      "Segurança, desempenho, código morto e economia do banco de produção, com lista priorizada.",
    markdown: auditoriaBanco20261023,
  },
  {
    slug: "seguranca-e-lgpd",
    title: "Segurança e LGPD",
    summary: "Papéis, dados, DPO, consentimentos e incidentes.",
    markdown: segurancaELgpd,
  },
  {
    slug: "glossario",
    title: "Glossário",
    summary: "Eva, Éden, Cofre, LSX, UAZAPI, Salvy, PA, cortesia e outros termos.",
    markdown: glossario,
  },
  {
    slug: "contatos-e-fornecedores",
    title: "Contatos e fornecedores",
    summary: "Fornecedores, painéis e quem cuida de cada relação.",
    markdown: contatosEFornecedores,
  },
  {
    slug: "integracoes",
    title: "Integrações",
    summary: "Cada serviço externo: estado, credencial, decisão e o que só o dono faz.",
    markdown: integracoes,
  },
  {
    slug: "meta-ads",
    title: "Meta Ads (Facebook e Instagram)",
    summary:
      "Passo a passo para ligar as campanhas da Meta à Eva: app, usuário do sistema, token e limites.",
    markdown: metaAds,
  },
  {
    slug: "release-manha-20261022",
    title: "Release da manhã (22/10)",
    summary: "Ordem de merge e deploy de 22/10, o que conferir e o que fica para depois.",
    markdown: releaseManha20261022,
  },
  {
    slug: "cruzeiro-life-pendencias",
    title: "Cruzeiro Life: perguntas em aberto",
    summary: "O que falta a Luto Cruzeiro do Sul responder, por prioridade, com a sugestão segura.",
    markdown: cruzeiroLifePendencias,
  },
];

export function getCompanyDoc(slug: string | undefined): CompanyDoc | null {
  if (!slug) return COMPANY_DOCS[0] ?? null;
  return COMPANY_DOCS.find((doc) => doc.slug === slug) ?? null;
}

/** Turns a relative link between docs (`fluxos.md#secao`) into the in-app route. */
export function resolveCompanyDocHref(href: string): string {
  const match = /^(?:\.\/)?([a-zA-Z0-9-]+)\.md(#.*)?$/.exec(href);
  if (!match) return href;
  const [, slug, hash = ""] = match;
  return `${COMPANY_DOCS_PATH}/${slug}${hash}`;
}

export type CompanyDocSegment =
  | { kind: "markdown"; text: string }
  | { kind: "table"; header: string[]; rows: string[][] };

function splitTableRow(line: string): string[] {
  const cells: string[] = [];
  let current = "";
  let inCode = false;
  for (let index = 0; index < line.length; index += 1) {
    const char = line[index];
    if (char === "`") inCode = !inCode;
    if (char === "\\" && line[index + 1] === "|") {
      current += "|";
      index += 1;
      continue;
    }
    if (char === "|" && !inCode) {
      cells.push(current);
      current = "";
      continue;
    }
    current += char;
  }
  cells.push(current);
  if (cells.length && cells[0].trim() === "") cells.shift();
  if (cells.length && cells[cells.length - 1].trim() === "") cells.pop();
  return cells.map((cell) => cell.trim());
}

const TABLE_SEPARATOR = /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$/;

/**
 * react-markdown ships without GitHub tables. The docs are table-heavy, so
 * pipe tables are split out here and rendered by the page; everything else
 * stays Markdown.
 */
export function splitCompanyDocTables(markdown: string): CompanyDocSegment[] {
  const lines = markdown.split(/\r?\n/);
  const segments: CompanyDocSegment[] = [];
  let buffer: string[] = [];
  let inFence = false;
  const flush = () => {
    if (buffer.length) segments.push({ kind: "markdown", text: buffer.join("\n") });
    buffer = [];
  };
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    if (/^\s*```/.test(line)) inFence = !inFence;
    const next = lines[index + 1];
    const startsTable =
      !inFence && line.trim().startsWith("|") && next !== undefined && TABLE_SEPARATOR.test(next);
    if (!startsTable) {
      buffer.push(line);
      continue;
    }
    flush();
    const header = splitTableRow(line);
    const rows: string[][] = [];
    index += 2;
    while (index < lines.length && lines[index].trim().startsWith("|")) {
      const cells = splitTableRow(lines[index]);
      while (cells.length < header.length) cells.push("");
      rows.push(cells.slice(0, header.length));
      index += 1;
    }
    index -= 1;
    segments.push({ kind: "table", header, rows });
  }
  flush();
  return segments;
}

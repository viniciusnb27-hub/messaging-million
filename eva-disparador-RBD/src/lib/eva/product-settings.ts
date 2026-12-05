import { getEvaPortfolioProduct, type EvaPortfolioProductCode } from "@/lib/eva/product-portfolio";

/**
 * Os ajustes de cada produto, em três blocos (Comercial, Financeiro, Produto).
 * Tudo que se configura num produto vive aqui e em nenhum outro lugar: os outros
 * espaços (Financeiro, Comercial, Sistema) só leem ou trazem um atalho para cá.
 *
 * `edit` abre o editor dentro da própria página do produto (?ajuste=<chave>);
 * `to` leva a uma tela que já existe e é o dono dessa configuração.
 */
export type ProductBlockKey = "comercial" | "financeiro" | "produto";

export type ProductSettingEditor =
  | "planos"
  | "degustacao"
  | "cortesia"
  | "lsx"
  | "academy"
  | "pedidos"
  | "cruzeiro";

export type ProductSettingCard = {
  key: string;
  title: string;
  description: string;
  /** Editor aberto dentro do produto. */
  edit?: ProductSettingEditor;
  /** Atalho para a tela que é dona da configuração. */
  to?: string;
};

export type ProductBlock = {
  key: ProductBlockKey;
  title: string;
  description: string;
  cards: readonly ProductSettingCard[];
};

const AGENTES: ProductSettingCard = {
  key: "agentes",
  title: "Agentes e chips",
  description: "Quem vende e atende este produto",
  to: "/fluxos?aba=agentes",
};
const COBRANCA: ProductSettingCard = {
  key: "cobranca",
  title: "Cobrança",
  description: "Boletos, Pix e cartão do produto",
  to: "/financeiro/operacao/receber",
};
const IMPOSTO: ProductSettingCard = {
  key: "imposto",
  title: "Imposto e alíquota",
  description: "Empresa emissora e alíquota em vigor",
  to: "/financeiro/notas-fiscais",
};

const MOBIMEDICAL: readonly ProductBlock[] = [
  {
    key: "comercial",
    title: "Comercial",
    description: "Como o produto é vendido",
    cards: [
      {
        key: "planos",
        title: "Planos e preços",
        description: "O que pode ser vendido no portal do paciente",
        edit: "planos",
      },
      {
        key: "degustacao",
        title: "Degustação",
        description: "Quanto o paciente experimenta antes de pagar",
        edit: "degustacao",
      },
      {
        key: "cortesia",
        title: "Cortesia",
        description: "Pacientes importados que usam sem cobrança",
        edit: "cortesia",
      },
      AGENTES,
    ],
  },
  {
    key: "financeiro",
    title: "Financeiro",
    description: "Quanto custa, quanto entra e quanto se repassa",
    cards: [
      COBRANCA,
      {
        key: "lsx",
        title: "Referência LSX por vida",
        description: "Custo por vida que sustenta os 30% da franquia (ajuste em Integrações → LSX)",
        edit: "lsx",
      },
      IMPOSTO,
      {
        key: "repasse",
        title: "Repasse da franquia",
        description: "Extrato e participação das revendas",
        to: "/gestao/equipe?aba=revendas",
      },
      {
        key: "carencia",
        title: "Carência",
        description: "Clientes com cobrança em atraso",
        to: "/crm/clientes",
      },
    ],
  },
  {
    key: "produto",
    title: "Produto",
    description: "O que é específico da MobiMedical",
    cards: [
      {
        key: "clinica",
        title: "Clínica e LSX",
        description: "Acesso dos pacientes, termos e prontidão",
        to: "/clinica",
      },
    ],
  },
];

const OUTROS = (produto: readonly ProductSettingCard[]): readonly ProductBlock[] => [
  {
    key: "comercial",
    title: "Comercial",
    description: "Como o produto é vendido",
    cards: [AGENTES],
  },
  {
    key: "financeiro",
    title: "Financeiro",
    description: "Cobrança e imposto",
    cards: [COBRANCA, IMPOSTO],
  },
  {
    key: "produto",
    title: "Produto",
    description: "O que é específico deste produto",
    cards: produto,
  },
];

const BLOCKS: Record<EvaPortfolioProductCode, readonly ProductBlock[]> = {
  MOBIMEDICAL,
  MOBIPEDIDOS: OUTROS([
    {
      key: "pedidos",
      title: "Cardápio e pedidos",
      description: "Endereço público, plano e integração",
      edit: "pedidos",
    },
  ]),
  FREEMOBI: OUTROS([]),
  CRUZEIRO_LIFE: OUTROS([
    {
      key: "cruzeiro",
      title: "Operação do plano de luto",
      description: "Empresa, mensagens, cobrança e telemedicina",
      edit: "cruzeiro",
    },
  ]),
  ACADEMY: OUTROS([
    {
      key: "academy",
      title: "Cursos, aulas e trilhas",
      description: "Criar, publicar e acompanhar a equipe",
      edit: "academy",
    },
    {
      key: "academy-abrir",
      title: "Abrir o Academy",
      description: "Ver como os alunos enxergam",
      to: "/academy",
    },
  ]),
};

export function productBlocks(code: EvaPortfolioProductCode): readonly ProductBlock[] {
  return BLOCKS[code];
}

/** Chave curta na URL (?produto=mobimedical ou /produtos/mobimedical) para o código do produto. */
export function productCodeFromSlug(slug: string | null | undefined) {
  if (!slug) return undefined;
  const wanted = slug.trim().toLowerCase().replace(/_/g, "-");
  return getEvaPortfolioProduct(wanted.replace(/-/g, "_"))?.code;
}

export function productSlug(code: EvaPortfolioProductCode) {
  return code.toLowerCase().replace(/_/g, "-");
}

export function productSettingHref(code: EvaPortfolioProductCode, editor?: string) {
  return editor
    ? `/produtos/${productSlug(code)}?ajuste=${editor}`
    : `/produtos/${productSlug(code)}`;
}

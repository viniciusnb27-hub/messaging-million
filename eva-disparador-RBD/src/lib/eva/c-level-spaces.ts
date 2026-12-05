import {
  BriefcaseBusiness,
  Building2,
  CircleDollarSign,
  Cpu,
  Gauge,
  Stethoscope,
  UtensilsCrossed,
  type LucideIcon,
} from "lucide-react";
import type { AppRole } from "@/hooks/useUserRole";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { EVA_PORTFOLIO_PRODUCTS, type EvaPortfolioProduct } from "@/lib/eva/product-portfolio";

export type CLevelAvailability = "available" | "preparation";

/** A real screen reachable from the executive shell. Never a redirect or a placeholder. */
export type CLevelDestination = {
  label: string;
  href: string;
  description: string;
  keywords?: readonly string[];
  /** Runtime capability required to see this destination in search and hubs. */
  capability?: string;
  /** Screens that only the server-confirmed owner can open. */
  ownerOnly?: boolean;
  availability?: CLevelAvailability;
  /**
   * Tela juntada a outra (decisão do dono de 26/10, item 14): sai da lista do menu e do hub
   * e aparece como atalho dentro da tela-mãe (este href). A rota continua abrindo.
   */
  juntarEm?: string;
  /** Flag da empresa que precisa estar ligada para o destino aparecer (desligada: escondido). */
  flag?: string;
};

export type CLevelSpaceId =
  | "dashboard"
  | "finance"
  | "mobipedidos"
  | "clinica"
  | "commercial"
  | "company"
  | "eva_system";

export type CLevelSpace = {
  id: CLevelSpaceId;
  title: string;
  href: string;
  icon: LucideIcon;
  description: string;
  capability: string;
  items: readonly CLevelDestination[];
};

function productDestination(product: EvaPortfolioProduct): CLevelDestination {
  return {
    label: product.name,
    href: product.href,
    description: product.description,
    keywords: product.keywords,
    capability: "executive.read",
    // O foco é a MobiMedical; os demais produtos ficam dentro do Portfólio, atalho na Empresa.
    ...(product.href === "/produtos/mobimedical" ? {} : { juntarEm: "/empresa" }),
  };
}

/**
 * Single source of truth for the executive (C-Level) information architecture.
 * The desktop rail, the mobile bar, the hub pages and the function search all
 * read from here. Every href must be a real, registered screen:
 * `tests/unit/c-level-spaces-navigation.test.ts` fails if one of them is a
 * hidden placeholder or a redirect.
 */
export const C_LEVEL_SPACES: readonly CLevelSpace[] = [
  {
    id: "dashboard",
    title: "Visão geral",
    href: "/dashboard",
    icon: Gauge,
    description:
      "Números do mês, o que precisa de atenção e atalhos para empresa, produtos e tecnologia.",
    capability: "executive.read",
    items: [
      {
        label: "Visão geral",
        href: "/dashboard",
        description: "Resumo executivo do mês",
        keywords: ["dashboard", "resumo", "início", "home"],
        capability: "executive.read",
      },

      {
        label: "Metas",
        href: "/gestao/metas",
        description: "Meta de receita do mês e metas da empresa",
        keywords: ["meta", "metas", "receita", "objetivo"],
        capability: "executive.read",
        flag: "eva.goals",
      },
      {
        label: "Relatórios",
        href: "/reports",
        description: "Resultados comerciais, conversão e canais",
        keywords: ["resultado", "relatório", "conversão", "meta", "venda"],
        capability: "executive.read",
        juntarEm: "/dashboard",
      },
      {
        label: "Manual: status e leads",
        href: "/sistema/manual/status-e-leads",
        description: "Status do cliente, cortesia, degustação, dono do lead e comissão",
        keywords: ["status", "cortesia", "degustação", "lead", "comissão", "canal", "regras"],
        capability: "executive.read",
      },
    ],
  },
  {
    id: "finance",
    title: "Financeiro",
    href: "/financeiro",
    icon: CircleDollarSign,
    description: "Resultado, caixa, compromissos, aprovações e fechamento em um só lugar.",
    capability: "finance.management.read",
    items: [
      {
        label: "Operação do dinheiro",
        href: "/financeiro",
        description: "Estorno, baixa em dinheiro, repasses e dinheiro por CNPJ",
        keywords: ["estorno", "baixa", "repasse", "cnpj", "dinheiro"],
        capability: "finance.management.read",
      },
      {
        label: "DRE",
        href: "/financeiro/dre",
        description: "Receita, margem e resultado gerencial",
        keywords: ["dre", "receita", "margem", "ebitda"],
        capability: "finance.management.read",
      },
      {
        label: "Notas fiscais",
        href: "/financeiro/notas-fiscais",
        description: "Nota de serviço emitida a cada pagamento, com status, reemissão e arquivos",
        keywords: ["nota fiscal", "nfs-e", "nfse", "imposto", "iss", "brasilnfe", "prefeitura"],
        capability: "finance.management.read",
      },
      {
        label: "Fluxo de caixa",
        href: "/financeiro/fluxo-caixa",
        description: "Entradas, saídas e projeção de caixa",
        keywords: ["caixa", "fluxo", "tesouraria", "projeção"],
        capability: "finance.cash.read",
        juntarEm: "/financeiro",
      },
      {
        label: "Saldos",
        href: "/financeiro/saldos",
        description: "Saldo das contas conectadas",
        keywords: ["saldo", "asaas", "banco"],
        capability: "finance.management.read",
      },
      {
        label: "Contas",
        href: "/financeiro/operacao/receber",
        description: "Receber, pagar, contratos e aprovações",
        keywords: ["receber", "recebível", "parcela", "cobrança"],
        capability: "finance.management.read",
      },
      {
        label: "Contas a pagar",
        href: "/financeiro/operacao/pagar",
        description: "Compromissos e vencimentos",
        keywords: ["pagar", "despesa", "vencimento", "fornecedor"],
        capability: "finance.management.read",
        juntarEm: "/financeiro/operacao/receber",
      },
      {
        label: "Aprovações financeiras",
        href: "/financeiro/operacao/aprovacoes",
        description: "Fila de aprovação de pagamentos",
        keywords: ["aprovar", "aprovação", "pagamento", "pagar"],
        capability: "finance.management.read",
        juntarEm: "/financeiro/operacao/receber",
      },
      {
        label: "Contratos",
        href: "/financeiro/operacao/contratos",
        description: "Contratos e parcelas vinculadas",
        keywords: ["contrato", "parcela"],
        capability: "finance.management.read",
        juntarEm: "/financeiro/operacao/receber",
      },
      {
        label: "Fechamento e contabilidade",
        href: "/financeiro/fechamento",
        description: "Fechamento semanal e mensal",
        keywords: ["fechamento", "contabilidade", "período", "comissão"],
        capability: "finance.closing.manage",
      },
    ],
  },
  {
    id: "commercial",
    title: "Comercial",
    href: "/crm",
    icon: BriefcaseBusiness,
    description: "Leads, pipeline, clientes, campanhas e conversas.",
    capability: "sales.workspace.read",
    items: [
      {
        label: "Leads e pipeline",
        href: "/crm",
        description: "Base comercial, funil e próximos passos",
        keywords: ["lead", "leads", "cliente", "crm", "pipeline", "funil"],
        capability: "sales.workspace.read",
      },
      {
        label: "Qualidade das conversas",
        href: "/crm/qualidade-conversas",
        description: "Nota da Eva nas vendas, objeções e sugestões de ajuste para aprovar",
        keywords: ["qualidade", "conversa", "nota", "objeção", "perda", "sugestão", "eva"],
        capability: "executive.read",
        flag: "eva.conversation_insights",
      },
      {
        label: "Clientes",
        href: "/crm/clientes",
        description:
          "Carteira, visão 360 e status: cortesia, degustação, paga por fora, carência (inadimplente), suspenso e cancelado",
        keywords: [
          "cliente",
          "carteira",
          "customer",
          "status",
          "cortesia",
          "degustação",
          "carência",
          "inadimplente",
          "suspenso",
          "paga por fora",
          "oportunidade",
        ],
        capability: "sales.workspace.read",
      },
      {
        label: "Aquisição",
        href: "/crm/aquisicao",
        description: "Painel de anúncios: investimento, leads, vendas e retorno por canal",
        keywords: [
          "aquisição",
          "anúncio",
          "anúncios",
          "meta",
          "google",
          "ads",
          "landing",
          "utm",
          "cpl",
          "roas",
        ],
        capability: "campaigns:manage",
      },
      {
        label: "Campanhas",
        href: "/campaigns",
        description: "Segmentos, aprovação e acompanhamento",
        keywords: ["campanha", "campanhas", "disparo", "whatsapp", "segmento"],
        capability: "campaigns:manage",
      },
      {
        label: "Atendimento",
        href: "/inbox",
        description: "Conversas ao vivo, histórico e transferências",
        keywords: [
          "conversa",
          "inbox",
          "atendimento",
          "handoff",
          "histórico",
          "log",
          "transferência",
        ],
        capability: "org.read",
      },
      {
        label: "Central de supervisão",
        href: "/operacao",
        description: "Exceções, filas e capacidade da equipe",
        keywords: ["supervisão", "operação", "fila", "exceção", "control tower"],
        capability: "org.read",
        juntarEm: "/dashboard",
      },
    ],
  },
  {
    id: "mobipedidos",
    title: "MobiPedidos",
    href: "/mobipedidos",
    icon: UtensilsCrossed,
    description: "Lojas de cardápio digital: quem vende, quem parou e quem está perto do limite.",
    capability: "executive.read",
    items: [
      {
        label: "Visão geral",
        href: "/mobipedidos",
        description: "Lojas, pedidos do mês e plano Free no limite",
        keywords: ["mobipedidos", "cardápio", "cardapio", "restaurante", "loja", "pedidos"],
        capability: "executive.read",
      },
      {
        label: "Lojas",
        href: "/mobipedidos/lojas",
        description: "Lista das lojas com plano, uso do mês e situação",
        keywords: ["lojas", "restaurantes", "plano free", "limite"],
        capability: "executive.read",
      },
      {
        label: "Saúde da integração",
        href: "/mobipedidos/saude",
        description:
          "Fila de cobrança por pedido, liberação de lojas e pedidos das últimas 24 horas",
        keywords: ["saúde", "integração", "fila", "falha"],
        capability: "executive.read",
      },
      {
        label: "Assinaturas",
        href: "/mobipedidos/assinaturas",
        description: "MRR, recebido e vencido no mês, inadimplência e link de venda",
        keywords: ["assinaturas", "mrr", "inadimplência", "link de venda", "receita"],
        capability: "executive.read",
      },
      {
        label: "Implantação",
        href: "/mobipedidos/implantacao",
        description: "Lojas em implantação e próximos passos",
        keywords: ["implantação", "onboarding", "loja nova"],
        capability: "executive.read",
      },
      {
        label: "Pendências",
        href: "/mobipedidos/pendencias",
        description: "O que precisa de ação na operação do MobiPedidos",
        keywords: ["pendências", "pendencias"],
        capability: "executive.read",
      },
    ],
  },
  {
    id: "clinica",
    title: "Clínica",
    href: "/clinica",
    icon: Stethoscope,
    description: "Operação da MobiMedical: pacientes, consultas, pendências e integração LSX.",
    capability: "executive.read",
    items: [
      {
        label: "Visão geral",
        href: "/clinica",
        description: "Pacientes, vínculos e prontidão da clínica",
        keywords: ["clínica", "clinica", "paciente", "portal", "mobimedical"],
        capability: "executive.read",
      },
      {
        label: "Pendências",
        href: "/clinica/pendencias",
        description: "O que precisa de ação na operação da clínica",
        keywords: ["pendências", "pendencias", "clínica"],
        capability: "executive.read",
        flag: "eva.clinic_backoffice",
      },
      {
        label: "Pacientes",
        href: "/clinica/pacientes",
        description: "Lista de pacientes, sem conteúdo clínico",
        keywords: ["pacientes", "clínica"],
        capability: "executive.read",
        flag: "eva.clinic_backoffice",
      },
      {
        label: "Consultas",
        href: "/clinica/consultas",
        description: "Consultas por situação e período",
        keywords: ["consultas", "agenda", "clínica"],
        capability: "executive.read",
        flag: "eva.clinic_backoffice",
      },
      {
        label: "Integração LSX",
        href: "/clinica/lsx",
        description: "Saúde da integração com a LSX",
        keywords: ["lsx", "integração", "clínica"],
        capability: "executive.read",
        flag: "eva.clinic_backoffice",
      },
      {
        label: "Ajustes",
        href: "/clinica/ajustes",
        description: "Configurações da clínica",
        keywords: ["ajustes", "configuração", "clínica"],
        capability: "executive.read",
        flag: "eva.clinic_backoffice",
      },
    ],
  },
  {
    id: "company",
    title: "Empresa",
    href: "/empresa",
    icon: Building2,
    description: "Dados da empresa, equipe, usuários e revendas.",
    capability: "executive.read",
    items: [
      {
        label: "Visão da empresa",
        href: "/empresa",
        description: "Dados, pessoas, usuários e revendas",
        keywords: ["empresa", "gestão", "eva"],
        capability: "executive.read",
      },
      {
        label: "Portfólio",
        href: "/produtos",
        description: "Produtos, estado e prioridades",
        keywords: ["produto", "produtos", "portfólio", "ecossistema"],
        capability: "executive.read",
      },
      {
        label: "Clientes e instâncias",
        href: "/produtos/instancias",
        description: "Quem usa cada produto, ligar/desligar e suporte",
        keywords: ["instância", "cliente", "tenant", "suporte", "gestorflow", "ligar", "desligar"],
        capability: "executive.read",
        flag: "eva.produtos_instancias",
      },
      // Um item por produto, direto do portfólio: nunca um segundo nome para o mesmo produto.
      ...EVA_PORTFOLIO_PRODUCTS.map(productDestination),
      {
        label: "Dados da empresa",
        href: "/empresa/dados",
        description: "Razão social, CNPJ e empresa emissora de nota",
        keywords: ["razão social", "cnpj", "endereço", "emissora", "nota fiscal", "imposto"],
        capability: "executive.read",
      },
      {
        label: "Equipe e revendas",
        href: "/gestao/equipe",
        description: "Estrutura, cargos e responsáveis; revendas, vendedores, contratos e comissão",
        keywords: [
          "equipe",
          "rh",
          "pessoas",
          "cargo",
          "time",
          "revenda",
          "revendas",
          "parceiro",
          "franquia",
          "comissão",
        ],
        capability: "org.read",
      },
      {
        label: "Usuários",
        href: "/admin/users",
        description: "Acessos e perfis da equipe",
        keywords: ["usuário", "usuários", "acesso", "perfil", "senha"],
        capability: "org.manage",
      },
      {
        label: "Quem fez o quê",
        href: "/gestao/historico-acoes",
        description: "Últimas ações nos clientes: o que cada vendedor e a Eva fizeram",
        keywords: ["histórico", "ações", "quem fez", "auditoria", "vendedor", "eva"],
        capability: "executive.read",
        flag: "eva.diretoria_historico_acoes",
      },
    ],
  },
  {
    id: "eva_system",
    title: "Sistema EVA",
    href: "/sistema",
    icon: Cpu,
    description: "Saúde, integrações, agentes, chips e manual da EVA.",
    capability: "executive.read",
    items: [
      {
        label: "Visão do sistema",
        href: "/sistema",
        description: "Estado das integrações, chips e agentes",
        keywords: ["sistema", "tecnologia", "status"],
        capability: "executive.read",
      },
      {
        label: "Saúde dos sistemas",
        href: "/sistema/saude",
        description: "Apps, release ativa, filas, agendador e chips num painel só",
        keywords: ["saúde", "saude", "status", "fila", "release", "readyz", "agendador", "uptime"],
        capability: "executive.read",
        ownerOnly: true,
      },
      {
        label: "Integrações",
        href: "/integracoes",
        description: "Serviços conectados e seu estado",
        keywords: ["integração", "integrações", "provider", "asaas", "salvy", "voz"],
        capability: "integrations.read",
        ownerOnly: true,
      },
      {
        label: "Flow e Agentes",
        href: "/fluxos",
        description:
          "O caminho do cliente desenhado passo a passo, com números ao vivo e os agentes",
        keywords: [
          "flow",
          "fluxo",
          "fluxos",
          "fluxograma",
          "funil",
          "jornada",
          "automação",
          "etapas",
        ],
        capability: "executive.read",
      },
      {
        label: "Blacklist da EVA",
        href: "/sistema/blacklist",
        description: "Quem pediu para sair (LGPD), por produto: números que não recebem mensagem",
        keywords: [
          "blacklist",
          "sair",
          "lgpd",
          "opt-out",
          "optout",
          "bloqueado",
          "descadastro",
          "não perturbe",
        ],
        capability: "executive.read",
        ownerOnly: true,
        flag: "eva.blacklist_eva",
      },
      {
        label: "Chips",
        href: "/devices",
        description: "Números de WhatsApp: conexão, aquecimento e plano de chips",
        keywords: [
          "chip",
          "chips",
          "dispositivo",
          "device",
          "conexão",
          "qr",
          "whatsapp",
          "aquecer",
          "aquecimento",
          "warmup",
          "plano",
          "salvy",
          "uazapi",
          "orçamento",
          "novo número",
        ],
        capability: "integrations.read",
      },
      {
        label: "Bússola",
        href: "/sistema/bussola",
        description:
          "O que é verdade, o que decidimos e o que falta: fatos, metas, pendências e ideias.",
        keywords: [
          "bússola",
          "bussola",
          "pendências",
          "metas",
          "decisões",
          "ideias",
          "riscos",
          "fatos",
        ],
        capability: "executive.read",
        flag: "eva.bussola_gestao",
      },
      {
        label: "Manual e documentação",
        href: "/sistema/manual",
        description:
          "Guia da Diretoria (produtos, regras, dinheiro, fluxos) e como a EVA funciona para operar sem o dono",
        keywords: [
          "manual",
          "guia",
          "ajuda",
          "faq",
          "perguntas",
          "glossário",
          "o que fazer",
          "documentação",
          "documentacao",
          "referência",
        ],
        capability: "executive.read",
      },
    ],
  },
] as const;

export function getCLevelSpace(id: CLevelSpaceId) {
  return C_LEVEL_SPACES.find((space) => space.id === id);
}

export function isExecutiveRole(role: AppRole | null) {
  return role === "admin" || role === "c_level";
}

/**
 * Controls visual access to the unified executive shell only. Executive
 * operators can see the same navigation as the owner, while `ownerCLevel`
 * remains the server-confirmed boundary for owner-only routes and mutations.
 */
export function hasExecutiveShellAccess(
  role: AppRole | null,
  context: EvaV11RuntimeContext | null | undefined,
) {
  return Boolean(context) && isExecutiveRole(role);
}

/**
 * Name the executive shell shows to people (header, drawer, browser tab).
 * Internal code, routes and RPCs keep the `c_level` / C-Level names.
 */
export const EXECUTIVE_PORTAL_NAME = "EVA Flow";

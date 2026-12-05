import type { NfseOverview } from "@/lib/eva/nfse";
import { missingSettings } from "@/lib/eva/nfse";

export type AjustesTone = "neutral" | "info" | "success" | "warning" | "danger";

/** Fonte de estado vivo de uma linha. Sem `live`, a linha não mostra selo. */
export type AjustesLive = "integrations" | "nfse" | "monthClose" | "whatsapp";

export type AjustesRow = {
  key: string;
  label: string;
  description: string;
  href: string;
  action: string;
  live?: AjustesLive;
};

export type AjustesGroup = {
  id: string;
  label: string;
  rows: readonly AjustesRow[];
};

/** Central de Ajustes: 8 grupos, cada linha leva a uma tela que já existe. */
export const AJUSTES_GROUPS: readonly AjustesGroup[] = [
  {
    id: "empresa-fiscal",
    label: "Empresa e fiscal",
    rows: [
      {
        key: "dados",
        label: "Dados da empresa",
        description: "Razão social, CNPJ e dados da empresa.",
        href: "/empresa/dados",
        action: "Abrir dados",
      },
      {
        key: "nfse",
        label: "Emissão de NFS-e",
        description: "Configuração da empresa emissora de nota fiscal de serviço.",
        href: "/empresa/dados",
        action: "Configurar nota",
        live: "nfse",
      },
    ],
  },
  {
    id: "equipe-acessos",
    label: "Equipe e acessos",
    rows: [
      {
        key: "usuarios",
        label: "Usuários",
        description: "Acessos e perfis da equipe.",
        href: "/admin/users",
        action: "Gerenciar usuários",
      },
      {
        key: "revendas",
        label: "Revendas",
        description: "Revendas, vendedores e comissão.",
        href: "/gestao/equipe?aba=revendas",
        action: "Abrir revendas",
      },
    ],
  },
  {
    id: "comercial",
    label: "Comercial",
    rows: [
      {
        key: "metas",
        label: "Metas",
        description: "Meta de receita do mês e da empresa.",
        href: "/gestao/metas",
        action: "Definir metas",
      },
      {
        key: "whatsapp",
        label: "WhatsApp transacional",
        description: "Cobranças e boas-vindas 1:1 pelo WhatsApp.",
        href: "/integracoes",
        action: "Ver integrações",
        live: "whatsapp",
      },
    ],
  },
  {
    id: "financeiro",
    label: "Financeiro",
    rows: [
      {
        key: "fechamento",
        label: "Fechamento do mês",
        description: "Fechamento semanal e mensal e remuneração.",
        href: "/financeiro/fechamento",
        action: "Abrir fechamento",
        live: "monthClose",
      },
      {
        key: "gateways",
        label: "Gateways de pagamento",
        description: "Gateways que recebem as cobranças.",
        href: "/integracoes/gateways",
        action: "Ver gateways",
      },
    ],
  },
  {
    id: "produtos",
    label: "Produtos",
    rows: [
      {
        key: "produtos",
        label: "Produtos e planos",
        description: "Catálogo de produtos e seus ajustes.",
        href: "/produtos",
        action: "Abrir produtos",
      },
      {
        key: "clinica",
        label: "Ajustes da clínica",
        description: "Configurações da clínica.",
        href: "/clinica/ajustes",
        action: "Abrir clínica",
      },
    ],
  },
  {
    id: "eva-agentes",
    label: "EVA e agentes",
    rows: [
      {
        key: "agentes",
        label: "Agentes da EVA",
        description: "Agentes, fluxos e automações.",
        href: "/agentes/orquestra",
        action: "Abrir agentes",
      },
      {
        key: "anuncios",
        label: "Central de anúncios",
        description: "Contas e configuração de anúncios.",
        href: "/integracoes/anuncios",
        action: "Abrir anúncios",
      },
    ],
  },
  {
    id: "integracoes",
    label: "Integrações",
    rows: [
      {
        key: "integracoes",
        label: "Serviços conectados",
        description: "Os serviços que a EVA usa e o estado de cada um.",
        href: "/integracoes",
        action: "Ver integrações",
        live: "integrations",
      },
    ],
  },
  {
    id: "sistema",
    label: "Sistema",
    rows: [
      {
        key: "blacklist",
        label: "Blacklist LGPD",
        description: "Números que pediram para sair.",
        href: "/sistema/blacklist",
        action: "Abrir blacklist",
      },
      {
        key: "seguranca",
        label: "Segurança",
        description: "Controles de segurança e acesso.",
        href: "/governanca/seguranca",
        action: "Abrir segurança",
      },
    ],
  },
];

export function ajustesHrefs(): string[] {
  return AJUSTES_GROUPS.flatMap((group) => group.rows.map((row) => row.href));
}

export type NfseChecklistItem = { label: string; ok: boolean };

/** Itens do "pronto para emitir": configuração salva, campos obrigatórios e flag. */
export function nfseChecklist(overview: NfseOverview): NfseChecklistItem[] {
  const missing = missingSettings(overview.settings);
  return [
    { label: "Configuração da empresa salva", ok: overview.settingsReady },
    {
      label: missing.length ? `Campos faltando: ${missing.join(", ")}` : "Campos obrigatórios",
      ok: missing.length === 0,
    },
    { label: "Emissão ligada (eva.nfse_emission)", ok: overview.flagEnabled },
  ];
}

export function monthLabelPt(periodMonth: string): string {
  const [year, month] = periodMonth.split("-").map(Number);
  if (!year || !month) return periodMonth;
  const name = new Date(year, month - 1, 1).toLocaleDateString("pt-BR", { month: "long" });
  return `${name} de ${year}`;
}

export function previousPeriodMonth(now: Date = new Date()): string {
  const d = new Date(now.getFullYear(), now.getMonth() - 1, 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
}

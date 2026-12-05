import { CLIENT_STATUSES, CLIENT_STATUS_LABEL } from "./client-status";

export type FilterOption = { value: string; label: string };

/** Valor "todos" dos filtros: o Radix Select não aceita valor vazio. */
export const FILTER_ALL = "todos";

/** Canais do lead (contrato da coordenação, seção 4). */
export const CHANNEL_OPTIONS: FilterOption[] = [
  { value: "ANUNCIO_META", label: "Anúncio Meta" },
  { value: "ANUNCIO_GOOGLE", label: "Anúncio Google" },
  { value: "SITE", label: "Site" },
  { value: "LANDING", label: "Landing page" },
  { value: "REDES", label: "Redes sociais" },
  { value: "WHATSAPP", label: "WhatsApp" },
  { value: "INDICACAO", label: "Indicação" },
  { value: "IMPORTACAO_LSX", label: "Importação LSX" },
  { value: "VENDEDOR", label: "Vendedor" },
  { value: "REVENDA", label: "Revenda" },
  { value: "FRANQUIA", label: "Franquia" },
  { value: "NAO_INFORMADO", label: "Não informado" },
];

export const PERIOD_OPTIONS: FilterOption[] = [
  { value: "hoje", label: "Hoje" },
  { value: "7d", label: "Últimos 7 dias" },
  { value: "30d", label: "Últimos 30 dias" },
  { value: "mes", label: "Este mês" },
  { value: "mes_anterior", label: "Mês anterior" },
];

export const STATUS_OPTIONS: FilterOption[] = CLIENT_STATUSES.map((status) => ({
  value: status,
  label: CLIENT_STATUS_LABEL[status],
}));

export type FilterBarValue = {
  empresa: string;
  periodo: string;
  canal: string;
  dono: string;
  status: string;
};

export const FILTER_BAR_DEFAULT: FilterBarValue = {
  empresa: FILTER_ALL,
  periodo: "30d",
  canal: FILTER_ALL,
  dono: FILTER_ALL,
  status: FILTER_ALL,
};

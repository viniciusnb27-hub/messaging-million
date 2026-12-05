import { z } from "zod";

/**
 * Contrato do Trem V1 "Eva Vende" (portal do vendedor). Todas as frentes compilam contra
 * este arquivo. Mudou algo aqui: avise a coordenação, não edite sozinho.
 * Detalhes de dono por arquivo e faixas de migration: docs/vender/CONTRATO-V1.md.
 */

// ── Flags (nascem OFF; dono: Ederson) ───────────────────────────────────────────────────────
export const FLAG_VENDER_V1 = "eva.vender_v1";
export const FLAG_VENDER_CAMPO = "eva.vender_campo";
export const FLAG_CAMPO_PIX_NA_TELA = "eva.campo_pix_na_tela";

// ── Rotas ───────────────────────────────────────────────────────────────────────────────────
export const VENDER_ROUTES = {
  home: "/vender",
  lead: (leadId: string) => `/vender/${encodeURIComponent(leadId)}`,
  sales: "/vender/vendas",
  customers: "/vender/clientes",
  field: "/vender/campo",
} as const;

/** Abas do cockpit do lead (query `?aba=`). */
export const COCKPIT_TABS = ["conversa", "venda", "cliente"] as const;
export type CockpitTab = (typeof COCKPIT_TABS)[number];
export const venderLeadHref = (leadId: string, tab: CockpitTab = "conversa") =>
  `${VENDER_ROUTES.lead(leadId)}?aba=${tab}`;

// ── Produto ─────────────────────────────────────────────────────────────────────────────────
export const VENDER_PRODUCT_CODES = ["MOBIMEDICAL", "MOBIPEDIDOS", "FREEMOBI"] as const;
export type VenderProductCode = (typeof VENDER_PRODUCT_CODES)[number];

export const VENDER_PRODUCT_LABEL: Record<VenderProductCode, string> = {
  MOBIMEDICAL: "MobiMedical",
  MOBIPEDIDOS: "MobiPedidos",
  FREEMOBI: "FreeMobi",
};

/** Por que um produto não pode ser vendido agora (texto vem do adaptador, em português). */
export type ProductAvailability =
  | { available: true }
  | {
      available: false;
      reason: "sales_disabled" | "no_plan" | "no_access" | "blocked";
      message: string;
    };

export type CustomerKind = "PERSON" | "COMPANY";

export type ProductPlan = {
  productCode: VenderProductCode;
  /** Código estável do plano (MobiMedical: INDIVIDUAL|DUAL|FAMILY|COMPANY_LIVES). */
  planCode: string;
  label: string;
  detail: string;
  /** Preço de referência em centavos; o valor cobrado é sempre o do servidor. */
  referenceMonthlyCents: number | null;
  customerKinds: readonly CustomerKind[];
  needsLives: boolean;
};

export type QuoteInput = {
  empresaId: string;
  productCode: VenderProductCode;
  customerKind: CustomerKind;
  planCode: string;
  lives: number | null;
};

export type QuoteResult = { monthlyCents: number; note: string | null };

export type CustomerDraft = {
  name: string;
  phone: string;
  /** CPF (11) ou CNPJ (14, numérico ou alfanumérico), sem máscara. */
  document: string;
  companyLegalName: string;
  email: string;
  postalCode: string;
  city: string;
  state: string;
};

export type ProposalStatus = "DRAFT" | "SENT" | "EXPIRED" | "ACCEPTED" | "CONFIRMED" | "CANCELLED";

export type ProposalView = {
  proposalId: string;
  leadId: string;
  productCode: VenderProductCode;
  planCode: string;
  planLabel: string;
  lives: number;
  monthlyCents: number;
  billing: "PIX" | "INVOICE";
  status: ProposalStatus;
  validUntil: string | null;
  /** Frase pronta para o vendedor: o que aconteceu e o que fazer a seguir. */
  nextStepText: string;
};

export type PaymentView = {
  state: "none" | "waiting_acceptance" | "waiting_payment" | "paid" | "overdue" | "cancelled";
  label: string;
  tone: "neutral" | "warning" | "success" | "danger";
};

export type SaveProposalInput = {
  empresaId: string;
  leadId: string;
  quote: QuoteInput;
  customer: CustomerDraft;
  send: boolean;
};

/** Um adaptador por produto. A tela nunca chama RPC de produto direto. */
export interface SaleProductAdapter {
  readonly code: VenderProductCode;
  readonly label: string;
  availability(empresaId: string): Promise<ProductAvailability>;
  listPlans(empresaId: string): Promise<ProductPlan[]>;
  quote(input: QuoteInput): Promise<QuoteResult>;
  saveProposal(input: SaveProposalInput): Promise<ProposalView>;
  cancelProposal(empresaId: string, proposalId: string): Promise<void>;
  listProposals(empresaId: string, leadId: string): Promise<ProposalView[]>;
  paymentOf(proposal: ProposalView | null): PaymentView;
  /** Texto do aviso ao cliente (sem "MobiMedical" fixo). */
  customerMessage(input: { contactName: string | null; validUntil: string | null }): string;
}

// ── Atendimentos abertos (pins, só no navegador) ────────────────────────────────────────────
export const OPEN_LEADS_MAX = 8;
export const OPEN_LEADS_STORAGE_KEY = "eva.vender.open-leads.v1";
export type OpenLeadPin = {
  leadId: string;
  name: string;
  productCode: VenderProductCode | null;
  openedAt: string;
};

// ── Próxima ação em 1 toque ─────────────────────────────────────────────────────────────────
export const NEXT_ACTION_PRESETS = [
  { key: "in_1h", label: "Daqui 1 hora" },
  { key: "tomorrow_9", label: "Amanhã 9h" },
  { key: "in_3d", label: "Em 3 dias" },
  { key: "in_1w", label: "Em 1 semana" },
] as const;
export type NextActionPresetKey = (typeof NEXT_ACTION_PRESETS)[number]["key"];

// ── Filas do Hoje ───────────────────────────────────────────────────────────────────────────
export const TODAY_QUEUE_KEYS = ["transferred", "due", "postsale", "cooling"] as const;
export type TodayQueueKey = (typeof TODAY_QUEUE_KEYS)[number];

export type LeadCardPrimaryAction = "reply" | "send_proposal" | "collect" | "call" | "open";

export type LeadCardModel = {
  leadId: string;
  contactName: string;
  contactNumber: string | null;
  productCode: VenderProductCode | null;
  stageName: string | null;
  queue: TodayQueueKey;
  primaryAction: LeadCardPrimaryAction;
  /** Uma frase: por que este lead está aqui agora. */
  reason: string;
  dueAt: string | null;
  conversationId: string | null;
  unread: number;
};

// ── RPCs novas (criadas por V1-E1/E2, SECURITY INVOKER) ─────────────────────────────────────
export const RPC = {
  postsaleQueue: "eva_seller_postsale_queue",
  productPlansList: "eva_product_plans_list",
  fieldMissionToday: "eva_field_mission_today",
  fieldVisitSetStatus: "eva_field_visit_set_status",
  fieldCheckin: "eva_field_checkin",
  fieldSalesToday: "eva_field_sales_today",
  /** Já existe; ganha p_product_code (default MOBIMEDICAL) e p_origem (default null). */
  vendedorVendaCriar: "eva_vendedor_venda_criar",
} as const;

const iso = z.string().min(10);

export const postsaleQueueItemSchema = z.object({
  leadId: z.uuid(),
  contactName: z.string(),
  productCode: z.string().nullable(),
  reason: z.enum([
    "no_first_use_24h",
    "pix_overdue_3d",
    "renewal_30d",
    "retention_pending",
    "withdrawal_open",
  ]),
  detail: z.string(),
  dueAt: iso.nullable(),
});
export type PostsaleQueueItem = z.infer<typeof postsaleQueueItemSchema>;
export const postsaleQueueSchema = z.object({
  enabled: z.boolean(),
  items: z.array(postsaleQueueItemSchema),
});

export const productPlanRowSchema = z.object({
  productCode: z.string(),
  planCode: z.string(),
  label: z.string(),
  monthlyCents: z.number().int().nonnegative(),
  billingInterval: z.string(),
  status: z.string(),
});
export const productPlansListSchema = z.object({
  enabled: z.boolean(),
  items: z.array(productPlanRowSchema),
});

// ── Campo (PAP) ─────────────────────────────────────────────────────────────────────────────
export const WORK_MODES = ["internal", "home_office", "field"] as const;
export type WorkMode = (typeof WORK_MODES)[number];
export const WORK_MODE_LABEL: Record<WorkMode, string> = {
  internal: "Interno",
  home_office: "Home office",
  field: "Externo (porta a porta)",
};
export type ContractType = "CLT" | "PJ" | "MEI";

export const VISIT_STATUSES = ["scheduled", "done", "no_answer", "sold", "rescheduled"] as const;
export type VisitStatus = (typeof VISIT_STATUSES)[number];
export const VISIT_STATUS_LABEL: Record<VisitStatus, string> = {
  scheduled: "Agendada",
  done: "Feita",
  no_answer: "Sem resposta",
  sold: "Vendi",
  rescheduled: "Reagendar",
};

export const fieldVisitSchema = z.object({
  visitId: z.uuid(),
  leadId: z.uuid().nullable(),
  contactName: z.string(),
  contactNumber: z.string().nullable(),
  address: z.string(),
  windowStart: iso.nullable(),
  windowEnd: iso.nullable(),
  status: z.enum(VISIT_STATUSES),
});
export type FieldVisit = z.infer<typeof fieldVisitSchema>;

export const fieldMissionTodaySchema = z.object({
  enabled: z.boolean(),
  mission: z
    .object({
      missionId: z.uuid(),
      city: z.string(),
      state: z.string(),
      teamName: z.string(),
      startsOn: z.string(),
      endsOn: z.string(),
      goalSales: z.number().int().nonnegative(),
      salesToday: z.number().int().nonnegative(),
      checkedIn: z.boolean(),
      productCodes: z.array(z.string()),
    })
    .nullable(),
  visits: z.array(fieldVisitSchema),
});
export type FieldMissionToday = z.infer<typeof fieldMissionTodaySchema>;

export const fieldSalesTodaySchema = z.object({
  enabled: z.boolean(),
  items: z.array(
    z.object({
      leadId: z.uuid(),
      contactName: z.string(),
      productCode: z.string().nullable(),
      monthlyCents: z.number().int().nonnegative(),
      status: z.string(),
    }),
  ),
  commissionForecastCents: z.number().int().nonnegative().nullable(),
});
export type FieldSalesToday = z.infer<typeof fieldSalesTodaySchema>;

/** Origem gravada em `crm_leads.routing_source` para vendas de rua. */
export const ROUTING_SOURCE_FIELD_SALE = "field_sale";
/** Código curto do vendedor no texto do QR "Fale com a Eva": `[v:ABC123]` no fim da mensagem. */
export const FIELD_SELLER_CODE_PATTERN = /\[v:([A-Z0-9]{6})\]/;
export const fieldWhatsappText = (productLabel: string, sellerCode: string) =>
  `Quero contratar o ${productLabel}. [v:${sellerCode}]`;
export const fieldWhatsappHref = (chipDigits: string, productLabel: string, sellerCode: string) =>
  `https://wa.me/${chipDigits}?text=${encodeURIComponent(fieldWhatsappText(productLabel, sellerCode))}`;

// ── Tokens visuais (registrar em src/styles.css, :root e .dark, e em @theme inline) ─────────
export const VENDER_TOKENS = [
  "--eva-v-surface",
  "--eva-v-surface-raised",
  "--eva-v-border",
  "--eva-v-action",
  "--eva-v-action-foreground",
  "--eva-v-product-mobimedical",
  "--eva-v-product-mobipedidos",
  "--eva-v-product-freemobi",
] as const;

// ── Props dos componentes compartilhados entre frentes (cada dono implementa; stubs já existem) ─
export type NovaVendaSheetProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
  defaultProductCode?: VenderProductCode;
  /** "field" = venda na porta (Campo). Muda textos e grava origem de campo. */
  origin?: "desk" | "field";
  /** Sem esta função, o sheet navega para venderLeadHref(leadId, "venda"). */
  onCreated?: (leadId: string) => void;
};

export type ProductPickerProps = {
  empresaId: string;
  value: VenderProductCode | null;
  onChange: (code: VenderProductCode) => void;
  /** Restringe aos produtos da missão de campo. */
  allowed?: readonly VenderProductCode[];
  disabled?: boolean;
};

export type PlanPickerProps = {
  plans: readonly ProductPlan[];
  value: string | null;
  onChange: (planCode: string) => void;
  disabled?: boolean;
};

export type CustomerFormProps = {
  value: CustomerDraft;
  onChange: (next: CustomerDraft) => void;
  kind: CustomerKind;
  /** Campos preenchidos pela IA: mostram a marca "da IA, confirme". */
  aiFilled?: readonly (keyof CustomerDraft)[];
  disabled?: boolean;
  /** O WhatsApp já foi confirmado antes: aparece preenchido e não é pedido de novo. */
  phoneLocked?: boolean;
  /** Texto de apoio sob o CPF/CNPJ (ex.: documento opcional na criação). */
  documentHelp?: string;
};

export type ProposalPanelProps = {
  empresaId: string;
  leadId: string;
  contactName: string | null;
  productCode: VenderProductCode | null;
  conversationId: string | null;
  captured?: { lives: number | null; kind: CustomerKind | null };
};

export type ClienteTabProps = {
  empresaId: string;
  leadId: string;
  contactName: string | null;
  contactNumber: string | null;
};

// ── Confirmação da venda pela Eva (decisão do dono, 08/11; envio pela UzAPI) ─────────────────
// "Como já fazemos hoje: o cliente só confirma a compra que acabou de fazer, como uma equipe de
// auditoria de vendas." Reaproveita o envio da proposta pelo WhatsApp (`eva_sales_proposal_send`,
// link profissional com aceite por CPF + código) disparado na hora em que o vendedor sobe a venda.
/** Exceção à barreira 5 da faixa transacional (já escreveu) só para venda subida pelo vendedor. */
export const FLAG_VENDER_PRIMEIRO_CONTATO = "eva.vender_primeiro_contato";
/** Motivo gravado na faixa transacional para esse envio. */
export const FIRST_CONTACT_REASON = "auditoria_venda";
/** RPC (E3): envia a confirmação da venda que o vendedor acabou de subir. */
export const RPC_FIRST_CONTACT_ENQUEUE = "eva_vendedor_primeiro_contato_enfileirar";

export const firstContactResultSchema = z.object({
  status: z.enum([
    "queued", // a confirmação vai sair pela faixa transacional agora
    "already_sent", // a Eva já mandou a confirmação desta venda
    "already_sent_phone", // este telefone já recebeu uma confirmação na janela da empresa (padrão 7 dias)
    "limit_seller_day", // cota diária do vendedor (padrão 50) contra abuso
    "limit_company_day", // cota diária da empresa (padrão 300) contra abuso
    "has_conversation", // o cliente já escreveu: a proposta segue pelo fluxo normal
    "no_open_proposal", // o vendedor ainda não montou a proposta
    "opted_out",
    "disabled", // flag desligada: use o QR (plano B)
    "not_allowed", // lead não foi criado por este vendedor no portal
    "origin_not_audited", // venda do funil: a auditoria vale só para venda do PAP (campo)
  ]),
  message: z.string(),
  scheduledFor: z.string().nullable(),
});
export type FirstContactResult = z.infer<typeof firstContactResultSchema>;

/** Texto curto da confirmação (o servidor monta; aqui só para prévia na tela). */
export const firstContactPreview = (input: {
  firstName: string;
  sellerName: string;
  productLabel: string;
  planLabel: string;
  monthlyLabel: string;
}) =>
  `Oi, ${input.firstName}! Aqui é a Eva, da ${input.productLabel}. Você acabou de contratar com ${input.sellerName} o plano ${input.planLabel}, por ${input.monthlyLabel} por mês. Você confirma a contratação? Toque no link para confirmar. Se algo estiver errado, responda aqui. Para não receber mais mensagens, responda SAIR.`;

/**
 * Mesma confirmação sem link (flag `eva.vender_auditoria_sem_link`, V1.1): o cliente responde SIM.
 * É a versão que sai para MobiPedidos e FreeMobi, que não têm link de proposta para a Eva mandar.
 */
export const firstContactPreviewNoLink = (input: {
  firstName: string;
  sellerName: string;
  productLabel: string;
  planLabel: string;
  monthlyLabel: string;
}) =>
  `Oi, ${input.firstName}! Aqui é a Eva, da ${input.productLabel}. Você acabou de contratar com ${input.sellerName} o plano ${input.planLabel}, por ${input.monthlyLabel} por mês. Responda SIM para confirmar ou NÃO RECONHEÇO. Para não receber mais mensagens, responda SAIR.`;

// ── Auditoria de venda (pedido do dono, 08/11) ──────────────────────────────────────────────
/**
 * Origem padronizada da venda, derivada no banco por `private.eva_sale_origin` (E3) a partir dos
 * dados que já existem. A auditoria dispara só para venda do PAP (ver `saleOriginNeedsAudit`).
 */
export const SALE_ORIGINS = [
  "whatsapp_eva", // a venda nasceu na conversa com a Eva: NÃO dispara auditoria
  "seller_portal", // Nova venda / proposta do vendedor no portal
  "field_sale", // vendedor externo (porta a porta)
  "partner_api", // API de parceiros (yatta-api)
  "manual", // venda manual (crm_manual_sales)
  "import", // importação
  "other", // qualquer origem futura ainda não mapeada
] as const;
export type SaleOrigin = (typeof SALE_ORIGINS)[number];
/**
 * Decisão do dono (09/11): a auditoria vale só para venda do PAP. Padrão do `config.audit_origins`
 * de `eva.vender_primeiro_contato`; o banco (`private.eva_sale_audit_applies`) também audita
 * `seller_portal`/`manual` de vendedor com `work_mode = 'field'` (`audit_field_sellers`, padrão true).
 */
export const AUDIT_ORIGINS_DEFAULT: readonly SaleOrigin[] = ["field_sale"];
/** Origens que nunca auditam, mesmo que a empresa as coloque em `audit_origins`. */
export const NEVER_AUDITED_ORIGINS: readonly SaleOrigin[] = [
  "whatsapp_eva",
  "import",
  "partner_api",
];
export const saleOriginNeedsAudit = (
  origin: SaleOrigin,
  allowed: readonly SaleOrigin[] = AUDIT_ORIGINS_DEFAULT,
) => !NEVER_AUDITED_ORIGINS.includes(origin) && allowed.includes(origin);

/** Estado da auditoria para o cockpit (read model `eva_vender_onboarding_status`, frente J). */
export const SALE_AUDIT_STATES = [
  "waiting_confirmation",
  "confirmed",
  "denied", // o cliente disse que não quer seguir; o supervisor confere (não cancela sozinho)
  "not_recognized", // "não reconheço": alerta de possível fraude ou erro; cobrança pausada
  "no_reply", // passou do prazo da empresa (padrão 24 h), calculado na leitura
  "onboarding",
  "onboarding_done",
  "opted_out", // cliente pediu para sair (SAIR ou CANCELAR sozinho); a venda não é desfeita
] as const;
export type SaleAuditState = (typeof SALE_AUDIT_STATES)[number];

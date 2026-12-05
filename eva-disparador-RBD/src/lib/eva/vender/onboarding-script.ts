/**
 * Frente J — roteiro do agente "Auditoria de venda + Onboarding" da Eva.
 *
 * Fonte de verdade das mensagens: `docs/vender/AGENTE-CONFIRMACAO-ONBOARDING.md`.
 * Tudo aqui é dado tipado e função pura: nada lê banco, relógio ou rede.
 * Valores e links chegam sempre do servidor; este arquivo só monta o texto.
 *
 * Tom: o mesmo da Eva hoje ("Aqui é a Eva, da MobiMedical.", "Qualquer dúvida, é só
 * responder aqui.", "Para não receber mais, responda SAIR."), em mensagens curtas.
 */
import { VENDER_PRODUCT_LABEL, type SaleOrigin, type VenderProductCode } from "./contract";

// ── Formatação ──────────────────────────────────────────────────────────────────────────────

/** Centavos para `R$ 39,90` (espaço comum, milhar com ponto). Valor negativo vira zero. */
export const formatCentsBRL = (cents: number): string => {
  const safe = Number.isFinite(cents) && cents > 0 ? Math.round(cents) : 0;
  const reais = Math.floor(safe / 100);
  const centavos = String(safe % 100).padStart(2, "0");
  const milhar = String(reais).replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `R$ ${milhar},${centavos}`;
};

/** Primeiro nome, com a primeira letra maiúscula. Nome vazio devolve "". */
export const firstNameOf = (fullName: string): string => {
  const first = fullName.trim().split(/\s+/)[0] ?? "";
  if (!first) return "";
  return first.charAt(0).toLocaleUpperCase("pt-BR") + first.slice(1).toLocaleLowerCase("pt-BR");
};

const capitalize = (text: string) => text.charAt(0).toLocaleUpperCase("pt-BR") + text.slice(1);

// ── Endereços fixos (o dono troca aqui se mudar o domínio) ─────────────────────────────────

/** Portal do paciente da MobiMedical. */
export const MOBIMEDICAL_PORTAL_URL = "https://paciente.yattatecnologia.com";
/** Painel do lojista do MobiPedidos (rota protegida; sem login vai para `/auth`). */
export const MOBIPEDIDOS_PANEL_URL = "https://pedidos.yattatecnologia.com/admin";

/** Endereços do MobiPedidos a partir do `panelUrl` (mesma origem). */
export const mobiPedidosUrls = (panelUrl: string) => {
  let origin = "https://pedidos.yattatecnologia.com";
  try {
    origin = new URL(panelUrl).origin;
  } catch {
    // `panelUrl` inválido: fica a produção.
  }
  return {
    auth: `${origin}/auth`,
    menu: `${origin}/admin/menu`,
    orders: `${origin}/ops/orders`,
    plan: `${origin}/admin/plano`,
  };
};

// ── Variáveis do roteiro ────────────────────────────────────────────────────────────────────

/** Código de plano da MobiMedical (o mesmo de `ProductPlan.planCode`). */
export type MobiMedicalPlanCode = "INDIVIDUAL" | "DUAL" | "FAMILY" | "COMPANY_LIVES";

/** Forma de pagamento que o servidor informa: PIX mensal (pré-pago) ou fatura mensal (pós-pago). */
export type PaymentMethod = "pix" | "invoice";

export type OnboardingScriptVars = {
  /** Origem padronizada da venda (`SALE_ORIGINS`). */
  origin: SaleOrigin;
  /** Nome do cliente como está na venda (o roteiro usa só o primeiro nome). */
  customerName: string;
  /** Vendedor que fez a venda. `null` em API de parceiro, importação e venda sem vendedor. */
  sellerName: string | null;
  /** Canal ou parceiro (API de parceiros, importação). `null` usa "pela Yatta". */
  channelName: string | null;
  productCode: VenderProductCode;
  /** Código estável do plano (MobiMedical: INDIVIDUAL|DUAL|FAMILY|COMPANY_LIVES). */
  planCode: string;
  /** Nome do plano para o cliente ("Familiar", "Completo"). */
  planLabel: string;
  /** Valor mensal em centavos, vindo do servidor. */
  monthlyCents: number;
  paymentMethod: PaymentMethod;
  /** Link de acesso da MobiMedical gerado pelo sistema. `null` usa o portal fixo. */
  accessUrl: string | null;
  /** Painel do lojista do MobiPedidos. `null` usa `MOBIPEDIDOS_PANEL_URL`. */
  panelUrl: string | null;
  /** Link público da loja (MobiPedidos, `/store/<slug>`). `null` quando ainda não há. */
  storeUrl: string | null;
};

const first = (v: OnboardingScriptVars) => firstNameOf(v.customerName);
/** ", Ana" ou "" quando não há nome. */
const nameSuffix = (v: OnboardingScriptVars) => (first(v) ? `, ${first(v)}` : "");
const product = (v: OnboardingScriptVars) => VENDER_PRODUCT_LABEL[v.productCode];
const price = (v: OnboardingScriptVars) => formatCentsBRL(v.monthlyCents);
/** Quem continua a conversa: o vendedor ou "nossa equipe". */
const who = (v: OnboardingScriptVars) => v.sellerName?.trim() || "nossa equipe";

export const PAYMENT_LABEL: Record<PaymentMethod, string> = {
  pix: "pago por PIX",
  invoice: "pago por fatura mensal",
};

/** Quantas pessoas, além do titular, cada plano MobiMedical aceita. */
export const MOBIMEDICAL_EXTRA_PEOPLE: Record<MobiMedicalPlanCode, number> = {
  INDIVIDUAL: 0,
  DUAL: 1,
  FAMILY: 2,
  COMPANY_LIVES: 0,
};

const isMobiMedicalPlan = (code: string): code is MobiMedicalPlanCode =>
  code === "INDIVIDUAL" || code === "DUAL" || code === "FAMILY" || code === "COMPANY_LIVES";

// ── Eventos e avisos ────────────────────────────────────────────────────────────────────────

/** Eventos que o sistema registra (nomes sugeridos; a ligação técnica grava). */
export const AGENT_J_EVENTS = [
  "sale_audit.sent",
  "sale_audit.confirmed",
  "sale_audit.denied",
  "sale_audit.not_recognized",
  "sale_audit.no_reply",
  "sale_audit.plan_change_requested",
  "sale_audit.question_answered",
  "sale_audit.clarification_asked",
  "sale_audit.opted_out",
  "sale_audit.handoff_requested",
  "sale_audit.health_alert",
  "onboarding.started",
  "onboarding.step_completed",
  "onboarding.data_collected",
  "onboarding.completed",
] as const;
export type AgentJEvent = (typeof AGENT_J_EVENTS)[number];

/** Quem recebe o aviso no cockpit. */
export type AgentJNotify = "seller" | "supervisor";

// ── Mensagens com no máximo 3 linhas ────────────────────────────────────────────────────────

/** Uma mensagem de WhatsApp: no máximo 3 linhas, uma pergunta por vez. */
export type ScriptMessage =
  | readonly [string]
  | readonly [string, string]
  | readonly [string, string, string];

/** Junta as linhas de uma mensagem para envio. */
export const renderMessage = (message: ScriptMessage): string => message.join("\n");

// ── Entrada: auditoria, só boas-vindas ou nada ──────────────────────────────────────────────

/**
 * - `audit`: venda que não nasceu no WhatsApp da Eva e tem valor a pagar.
 * - `welcome_only`: plano grátis (ex.: MobiPedidos Free), sem auditoria de pagamento.
 * - `none`: venda nascida na conversa com a Eva (`whatsapp_eva`): não dispara nada.
 */
export type AgentJEntry = "audit" | "welcome_only" | "none";

export const agentJEntry = (
  v: Pick<OnboardingScriptVars, "origin" | "monthlyCents">,
): AgentJEntry => {
  // Quem recebe a auditoria é o banco que decide (private.eva_sale_audit_applies); aqui só o texto.
  if (v.origin === "whatsapp_eva") return "none";
  return v.monthlyCents > 0 ? "audit" : "welcome_only";
};

// ── (a) Primeira mensagem da auditoria, por origem ──────────────────────────────────────────

/** Como a venda é apresentada na 2ª linha, por origem. */
const saleLine = (v: OnboardingScriptVars): string => {
  const plan = `o plano ${v.planLabel}, por ${price(v)} por mês, ${PAYMENT_LABEL[v.paymentMethod]}`;
  const seller = v.sellerName?.trim();
  const channel = v.channelName?.trim();
  const viaChannel = channel ? `por meio de ${channel}` : "pela Yatta";
  switch (v.origin) {
    case "seller_portal":
      return seller
        ? `Você acabou de contratar com ${seller} ${plan}.`
        : `Você acabou de contratar com a nossa equipe ${plan}.`;
    case "field_sale":
      return seller
        ? `Você acabou de contratar com ${seller}, no atendimento presencial, ${plan}.`
        : `Você acabou de contratar no atendimento presencial ${plan}.`;
    case "manual":
      return seller
        ? `Registramos a sua contratação com ${seller}: ${plan}.`
        : `Registramos a sua contratação pela Yatta: ${plan}.`;
    case "partner_api":
    case "import":
    case "other":
    case "whatsapp_eva":
      return `Recebemos a sua contratação ${viaChannel}: ${plan}.`;
  }
};

/** Última linha da auditoria: SIM, NÃO RECONHEÇO e o SAIR de sempre. */
export const AUDIT_ANSWER_LINE =
  "Responda SIM para confirmar ou NÃO RECONHEÇO. Para não receber mais, responda SAIR.";

/**
 * Primeira mensagem (sai pela faixa transacional, motivo `auditoria_venda`, uma vez por venda).
 * `null` quando a venda não leva auditoria (`whatsapp_eva` ou plano grátis).
 */
export const auditMessage = (v: OnboardingScriptVars): ScriptMessage | null => {
  if (agentJEntry(v) !== "audit") return null;
  return [
    `Oi${nameSuffix(v)}! Aqui é a Eva, da ${product(v)}, conferindo a sua contratação.`,
    saleLine(v),
    AUDIT_ANSWER_LINE,
  ];
};

/**
 * Versão com link da primeira mensagem (flag `eva.vender_auditoria_sem_link` desligada): o cliente
 * confirma pelo link da proposta. Só vale para a MobiMedical; produto não tem link de proposta.
 */
export const auditMessageWithLink = (
  v: OnboardingScriptVars,
  link: string,
): ScriptMessage | null => {
  const base = auditMessage(v);
  if (!base) return null;
  return [
    base[0],
    saleLine(v),
    `Confirme pelo link: ${link} . Não reconhece? Responda NÃO RECONHEÇO. Para não receber mais, responda SAIR.`,
  ];
};

/** Repergunta quando a resposta não deu para entender (uma vez só). */
export const clarificationMessage = (v: OnboardingScriptVars): ScriptMessage => [
  `Só para eu ter certeza${nameSuffix(v)}:`,
  `você confirma o plano ${v.planLabel} da ${product(v)}, por ${price(v)} por mês?`,
  "Responda SIM ou NÃO RECONHEÇO.",
];

// ── (b) Confirmou: aceite, contrato e cobrança de sempre ────────────────────────────────────

export const confirmedMessage = (v: OnboardingScriptVars): ScriptMessage => [
  `Obrigada por confirmar${nameSuffix(v)}!`,
  "Agora é só seguir pelo link que o sistema te manda, para aceitar e pagar.",
  "Assim que o pagamento for confirmado, te mostro como começar.",
];

/** Cliente diz "já paguei" antes de o sistema confirmar. */
export const paymentPendingMessage = (v: OnboardingScriptVars): ScriptMessage => [
  `Obrigada${nameSuffix(v)}!`,
  "Assim que o sistema confirmar o pagamento, eu te aviso por aqui.",
];

// ── (c) Onboarding por produto ──────────────────────────────────────────────────────────────

export type OnboardingStepId =
  | "welcome"
  | "first_access"
  | "urgent_care"
  | "dependents"
  | "company_lives"
  | "fidelity"
  | "menu"
  | "first_order"
  | "plan_rules"
  | "next_steps";

export type OnboardingStep = { id: OnboardingStepId; message: ScriptMessage };

const welcomeStep = (v: OnboardingScriptVars): OnboardingStep => ({
  id: "welcome",
  message:
    agentJEntry(v) === "welcome_only"
      ? [
          `Oi${nameSuffix(v)}! Aqui é a Eva. Boas-vindas à ${product(v)}.`,
          "Vou te mostrar em poucas mensagens como começar.",
        ]
      : [
          `Pagamento confirmado${nameSuffix(v)}! Boas-vindas à ${product(v)}.`,
          "Vou te mostrar em poucas mensagens como começar.",
        ],
});

const FIDELITY_LINES = [
  "O plano tem fidelidade de 12 meses, contada da ativação.",
  "Cancelando antes, a multa é 30% das mensalidades que faltam, e o portal mostra o valor antes.",
] as const;
const WITHDRAWAL_LINE =
  "Se desistir em até 7 dias da ativação, não paga multa e recebe o valor de volta.";

/** Fidelidade da MobiMedical. Empresa não tem o arrependimento de 7 dias (só pessoa física). */
const mobiMedicalFidelity = (planCode: string): ScriptMessage =>
  planCode === "COMPANY_LIVES" ? [...FIDELITY_LINES] : [...FIDELITY_LINES, WITHDRAWAL_LINE];

const mobiMedicalSteps = (v: OnboardingScriptVars): OnboardingStep[] => {
  const plan: MobiMedicalPlanCode = isMobiMedicalPlan(v.planCode) ? v.planCode : "INDIVIDUAL";
  const portal = v.accessUrl ?? MOBIMEDICAL_PORTAL_URL;
  const steps: OnboardingStep[] = [
    welcomeStep(v),
    {
      id: "first_access",
      message: [
        `Para entrar, abra o portal: ${portal}`,
        "Digite seu CPF e o código que chega aqui no WhatsApp.",
        "Depois crie um PIN de 4 números para as próximas vezes.",
      ],
    },
    {
      id: "urgent_care",
      message: [
        "Precisou de médico? No portal, toque em Pronto Atendimento, 24 horas por dia.",
        "A triagem leva até 3 minutos e o atendimento médico, até 10 minutos no total.",
        "Em emergência, ligue 192 (SAMU) ou vá ao pronto-socorro.",
      ],
    },
  ];
  const extra = MOBIMEDICAL_EXTRA_PEOPLE[plan];
  if (extra > 0) {
    steps.push({
      id: "dependents",
      message: [
        `Seu plano ${v.planLabel} inclui mais ${extra === 1 ? "1 pessoa" : `${extra} pessoas`} além de você.`,
        "Cadastre no portal, com o CPF de cada uma.",
        "Cada pessoa ganha o próprio acesso.",
      ],
    });
  }
  if (plan === "COMPANY_LIVES") {
    steps.push({
      id: "company_lives",
      message: [
        "Agora cadastre no portal o CPF de cada pessoa da equipe, até o número de vidas contratado.",
        "Cada pessoa cadastrada ganha o próprio acesso.",
      ],
    });
  }
  const intro = "Combinado importante: o plano tem fidelidade de 12 meses, contada da ativação.";
  steps.push({
    id: "fidelity",
    message:
      plan === "COMPANY_LIVES"
        ? [intro, FIDELITY_LINES[1]]
        : [intro, FIDELITY_LINES[1], WITHDRAWAL_LINE],
  });
  return steps;
};

const mobiPedidosSteps = (v: OnboardingScriptVars): OnboardingStep[] => {
  const urls = mobiPedidosUrls(v.panelUrl ?? MOBIPEDIDOS_PANEL_URL);
  return [
    welcomeStep(v),
    {
      id: "first_access",
      message: [
        `Para entrar no painel da sua loja, abra: ${urls.auth}`,
        "Use o mesmo e-mail e senha da sua conta EVA.",
      ],
    },
    {
      id: "menu",
      message: [
        `Primeiro passo: monte o cardápio em ${urls.menu}, com categorias, produtos e preços.`,
        "Ajuste também horários, entrega e formas de pagamento.",
        "No fim, toque em Publicar.",
      ],
    },
    {
      id: "first_order",
      message: [
        v.storeUrl
          ? `O link da sua loja é ${v.storeUrl}. Divulgue no Instagram e no WhatsApp.`
          : "Com o cardápio publicado, o painel mostra o link da sua loja. Divulgue no Instagram e no WhatsApp.",
        `Os pedidos chegam em ${urls.orders}.`,
        "Confirme cada pedido para ele ir para a cozinha.",
      ],
    },
    {
      id: "plan_rules",
      message: [
        "O MobiPedidos não tem fidelidade, multa nem taxa de adesão.",
        `Você acompanha o seu plano em ${urls.plan}.`,
      ],
    },
  ];
};

const freeMobiSteps = (v: OnboardingScriptVars): OnboardingStep[] => [
  {
    id: "welcome",
    message: [`Boas-vindas à ${product(v)}${nameSuffix(v)}!`, "Sua contratação está registrada."],
  },
];

const nextStepsStep = (v: OnboardingScriptVars): OnboardingStep => ({
  id: "next_steps",
  message:
    v.productCode === "FREEMOBI"
      ? [
          `${capitalize(who(v))} vai te chamar para combinar os próximos passos.`,
          "Qualquer dúvida, é só responder aqui.",
        ]
      : ["Pronto, está tudo certo para começar!", "Qualquer dúvida, é só responder aqui."],
});

/** Passos do onboarding, na ordem, para o produto e o plano da venda. Sempre termina em `next_steps`. */
export const onboardingSteps = (v: OnboardingScriptVars): OnboardingStep[] => {
  const byProduct: Record<VenderProductCode, (x: OnboardingScriptVars) => OnboardingStep[]> = {
    MOBIMEDICAL: mobiMedicalSteps,
    MOBIPEDIDOS: mobiPedidosSteps,
    FREEMOBI: freeMobiSteps,
  };
  return [...byProduct[v.productCode](v), nextStepsStep(v)];
};

// ── (d) Coleta dos dados que faltam ─────────────────────────────────────────────────────────

/**
 * Só dados de cadastro. Nunca dado de saúde. CPF não entra: já está na venda.
 * Os três casam com `SET_LEAD_FIELD` (name, email, birth_date).
 */
export type CollectableField = "name" | "email" | "birth_date";

export const COLLECTABLE_FIELDS_BY_PRODUCT: Record<VenderProductCode, readonly CollectableField[]> =
  {
    MOBIMEDICAL: ["name", "email", "birth_date"],
    MOBIPEDIDOS: ["name", "email"],
    FREEMOBI: ["name", "email"],
  };

export const FIELD_QUESTION: Record<CollectableField, string> = {
  name: "Para completar seu cadastro: qual é o seu nome completo?",
  email: "Qual é o seu melhor e-mail?",
  birth_date: "Qual é a sua data de nascimento? Pode ser assim: 15/03/1980.",
};

/** Próximo dado que falta, um por vez, na ordem do produto. `null` quando nada falta. */
export const nextMissingField = (
  productCode: VenderProductCode,
  known: Partial<Record<CollectableField, string | null>>,
): CollectableField | null =>
  COLLECTABLE_FIELDS_BY_PRODUCT[productCode].find((f) => !known[f]?.trim()) ?? null;

export const dataThanksMessage = (v: OnboardingScriptVars): ScriptMessage => [
  `Obrigada${nameSuffix(v)}! Cadastro completo.`,
];

// ── (e) Despedida ───────────────────────────────────────────────────────────────────────────

export const farewellMessage = (v: OnboardingScriptVars): ScriptMessage =>
  v.sellerName?.trim()
    ? [
        `Foi um prazer${nameSuffix(v)}!`,
        `Quem te atendeu foi ${v.sellerName.trim()}, e eu sigo por aqui se precisar.`,
      ]
    : [`Foi um prazer${nameSuffix(v)}!`, "Eu sigo por aqui se precisar."];

// ── (f) Ramos ───────────────────────────────────────────────────────────────────────────────

export type BranchId =
  | "confirmed"
  | "denied"
  | "not_recognized"
  | "plan_change"
  | "price_question"
  | "fine_question"
  | "unclear"
  | "no_reply"
  | "opt_out"
  | "health_emergency"
  | "human_requested";

export type BranchOutcome = {
  branch: BranchId;
  /** Mensagens ao cliente, na ordem. Vazio quando a Eva não fala nada. */
  messages: ScriptMessage[];
  event: AgentJEvent;
  notify: readonly AgentJNotify[];
  /** A IA para de responder e a conversa fica com o vendedor ou a equipe. */
  handoff: boolean;
  /** O agente encerra o roteiro (não manda mais nada sozinho). */
  stopsScript: boolean;
  /** Pausa automática de cobrança: fora do V1 (pendência do dono). Sempre false por enquanto. */
  pausesBilling: boolean;
};

/** Configuração por empresa (decisão da coordenação, até o dono confirmar). */
export type AgentJConfig = {
  /** Horas sem resposta para virar `no_reply` (`no_reply_hours`). Padrão 24. */
  noReplyHours: number;
  /** Avisar também o supervisor (`notify_supervisor`). Padrão sim. */
  notifySupervisor: boolean;
};

export const AGENT_J_DEFAULT_CONFIG: AgentJConfig = { noReplyHours: 24, notifySupervisor: true };

/** Momento da conversa que muda a resposta de um ramo. */
export type BranchContext = {
  /** O cliente já confirmou a venda (SAIR depois disso não desfaz a venda). */
  alreadyConfirmed: boolean;
};

const DEFAULT_CONTEXT: BranchContext = { alreadyConfirmed: false };

const withSupervisor = (config: AgentJConfig): readonly AgentJNotify[] =>
  config.notifySupervisor ? ["seller", "supervisor"] : ["seller"];

const fineAnswer = (v: OnboardingScriptVars): ScriptMessage => {
  if (v.productCode === "MOBIPEDIDOS") {
    return [
      "O MobiPedidos não tem fidelidade nem multa.",
      "Você pode cancelar quando quiser, na tela Plano do painel.",
    ];
  }
  if (v.productCode === "MOBIMEDICAL") return mobiMedicalFidelity(v.planCode);
  return [`Essa dúvida ${who(v)} responde certinho.`, "Já pedi para falar com você por aqui."];
};

const askToConfirmAgain: ScriptMessage = ["Posso seguir com a sua confirmação?"];

const outcome = (
  branch: BranchId,
  rest: Omit<BranchOutcome, "branch" | "pausesBilling"> & { pausesBilling?: boolean },
): BranchOutcome => ({ branch, pausesBilling: false, ...rest });

/**
 * Desfecho de cada ramo: mensagens, evento, quem é avisado.
 * Nenhum ramo cancela a venda sozinho: negação e "não reconheço" vão para o supervisor conferir.
 */
export const branchOutcome = (
  branch: BranchId,
  v: OnboardingScriptVars,
  config: AgentJConfig = AGENT_J_DEFAULT_CONFIG,
  ctx: BranchContext = DEFAULT_CONTEXT,
): BranchOutcome => {
  switch (branch) {
    case "confirmed":
      return outcome(branch, {
        messages: [confirmedMessage(v)],
        event: "sale_audit.confirmed",
        notify: ["seller"],
        handoff: false,
        stopsScript: false,
      });
    case "denied":
      return outcome(branch, {
        messages: [
          [
            `Entendi${nameSuffix(v)}. Obrigada por avisar.`,
            "Não vou seguir com essa contratação agora.",
            "Nossa equipe vai conferir e falar com você por aqui.",
          ],
        ],
        event: "sale_audit.denied",
        notify: withSupervisor(config),
        handoff: true,
        stopsScript: true,
      });
    case "not_recognized":
      return outcome(branch, {
        messages: [
          [
            `Obrigada por avisar${nameSuffix(v)}.`,
            "Nossa equipe vai verificar essa venda e te retorna por aqui.",
          ],
        ],
        event: "sale_audit.not_recognized",
        notify: withSupervisor(config),
        handoff: true,
        stopsScript: true,
      });
    case "plan_change":
      return outcome(branch, {
        messages: [
          ["Sem problema!", `Vou pedir para ${who(v)} ajustar o plano com você por aqui.`],
        ],
        event: "sale_audit.plan_change_requested",
        notify: ["seller"],
        handoff: true,
        stopsScript: true,
      });
    case "price_question":
      return outcome(branch, {
        messages: [
          [
            `O plano ${v.planLabel} custa ${price(v)} por mês, ${PAYMENT_LABEL[v.paymentMethod]}.`,
            "Esse é o valor do sistema.",
          ],
          askToConfirmAgain,
        ],
        event: "sale_audit.question_answered",
        notify: [],
        handoff: false,
        stopsScript: false,
      });
    case "fine_question": {
      const hasRule = v.productCode !== "FREEMOBI";
      return outcome(branch, {
        messages: hasRule ? [fineAnswer(v), askToConfirmAgain] : [fineAnswer(v)],
        event: hasRule ? "sale_audit.question_answered" : "sale_audit.handoff_requested",
        notify: hasRule ? [] : ["seller"],
        handoff: !hasRule,
        stopsScript: !hasRule,
      });
    }
    case "unclear":
      return outcome(branch, {
        messages: [clarificationMessage(v)],
        event: "sale_audit.clarification_asked",
        notify: [],
        handoff: false,
        stopsScript: false,
      });
    case "no_reply":
      return outcome(branch, {
        messages: [],
        event: "sale_audit.no_reply",
        notify: withSupervisor(config),
        handoff: false,
        stopsScript: true,
      });
    case "opt_out":
      return outcome(branch, {
        messages: [
          ctx.alreadyConfirmed
            ? [
                `Pronto${nameSuffix(v)}. Você não vai mais receber mensagens da Eva.`,
                "Sua contratação continua valendo. Se precisar, é só chamar.",
              ]
            : [
                `Pronto${nameSuffix(v)}. Você não vai mais receber mensagens da Eva.`,
                "Se precisar, é só chamar.",
              ],
        ],
        event: "sale_audit.opted_out",
        notify: ["seller"],
        handoff: false,
        stopsScript: true,
      });
    case "health_emergency":
      return outcome(branch, {
        messages: [
          [
            "Isso pode ser urgente.",
            "Ligue agora para o SAMU 192 ou vá ao pronto-socorro mais perto.",
            "Se for sofrimento emocional, o CVV atende no 188, a qualquer hora.",
          ],
        ],
        event: "sale_audit.health_alert",
        notify: withSupervisor(config),
        handoff: true,
        stopsScript: true,
      });
    case "human_requested":
      return outcome(branch, {
        messages: [[`Claro! Vou chamar ${who(v)} para falar com você por aqui.`]],
        event: "sale_audit.handoff_requested",
        notify: ["seller"],
        handoff: true,
        stopsScript: true,
      });
  }
};

// ── Sem resposta (calculado na leitura, sem pg_cron) ────────────────────────────────────────

/** Prazo padrão para considerar "sem resposta" (por empresa: `no_reply_hours`). */
export const NO_REPLY_HOURS = AGENT_J_DEFAULT_CONFIG.noReplyHours;

/** Texto do cockpit para o vendedor e o supervisor. */
export const noReplyCockpitLabel = (input: {
  customerName: string;
  sellerName: string | null;
  planLabel: string;
  hours?: number;
}): string => {
  const hours = input.hours ?? NO_REPLY_HOURS;
  const name = firstNameOf(input.customerName) || "O cliente";
  const seller = input.sellerName?.trim() ? ` (vendedor: ${input.sellerName.trim()})` : "";
  return `Sem resposta: ${name} não confirmou o plano ${input.planLabel}${seller} em ${hours} ${hours === 1 ? "hora" : "horas"}. Ligue ou mande mensagem pelo Inbox.`;
};

/** Texto do alerta de "não reconheço" no cockpit (vendedor e supervisor). */
export const notRecognizedCockpitLabel = (input: {
  customerName: string;
  planLabel: string;
}): string => {
  const name = firstNameOf(input.customerName) || "O cliente";
  return `Possível fraude ou erro: ${name} não reconheceu o plano ${input.planLabel}. Se já houver cobrança criada para esta venda, revise antes que ela saia.`;
};

/**
 * Verdadeiro quando a auditoria saiu há `hours` horas ou mais e o cliente não respondeu.
 * Datas em ISO; data inválida nunca conta como sem resposta.
 */
export const isNoReply = (input: {
  sentAt: string;
  lastCustomerReplyAt: string | null;
  now: string;
  hours?: number;
}): boolean => {
  const sent = Date.parse(input.sentAt);
  const now = Date.parse(input.now);
  if (Number.isNaN(sent) || Number.isNaN(now)) return false;
  if (input.lastCustomerReplyAt) {
    const reply = Date.parse(input.lastCustomerReplyAt);
    if (!Number.isNaN(reply) && reply >= sent) return false;
  }
  return now - sent >= (input.hours ?? NO_REPLY_HOURS) * 3_600_000;
};

// ── Leitura simples da resposta (apoio; o opt-out oficial é `_shared/optout.ts`) ────────────

const normalize = (text: string) =>
  text
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^a-z0-9 ]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();

const HEALTH =
  /\b(dor no peito|falta de ar|nao consigo respirar|desmai\w*|sangr\w*|convuls\w*|me matar|suicid\w*|tirar minha vida|muito prostrad\w*|infarto|avc)\b/;
/** Na auditoria, "CANCELAR" sozinho é opt-out (filtro optout.ts, antes do agente). Negação é frase como "não confirmo". */
const OPT_OUT = /^(sair|parar|pare|stop)$|\bnao quero (mais )?receber\b/;
const HUMAN =
  /\b(falar com (uma |um )?(pessoa|atendente|humano|vendedor\w*|consultor\w*)|quero (uma )?pessoa|atendente)\b/;
const NOT_RECOGNIZED =
  /\b(nao reconhec\w*|nao fui eu|nao comprei|nao autorizei|nao contratei|nao pedi|desconhec\w*|golpe|fraude)\b/;
const DENY =
  /^(nao|n|nao obrigad[oa]|nao confirmo)$|\b(nao confirmo|nao quero|desist\w*|quero cancelar)\b/;
const PLAN_CHANGE =
  /\b(mudar|trocar|alterar) (o |de )?plano\b|\boutro plano\b|\bplano (errado|diferente)\b/;
const FINE = /\b(multa|fidelidade|cancelar depois|carencia|contrato)\b/;
const PRICE = /\b(quanto|preco|valor|caro|mensalidade|taxa)\b/;
const CONFIRM =
  /^(sim|s|ss|confirmo|confirmado|isso|certo|correto|ok|pode|pode seguir|isso mesmo|fui eu|sim confirmo|sim fui eu)$|\b(confirmo|eu confirmo|fui eu sim)\b/;

/**
 * Classificação de apoio para a ligação técnica registrar o evento certo.
 * Prioridade: saúde, opt-out, pessoa, não reconheço, negação, mudança de plano, multa, preço, confirmação.
 */
export const detectReplyBranch = (text: string): BranchId => {
  const t = normalize(text);
  if (!t) return "unclear";
  if (HEALTH.test(t)) return "health_emergency";
  if (OPT_OUT.test(t)) return "opt_out";
  if (HUMAN.test(t)) return "human_requested";
  if (NOT_RECOGNIZED.test(t)) return "not_recognized";
  if (PLAN_CHANGE.test(t)) return "plan_change";
  if (FINE.test(t)) return "fine_question";
  if (DENY.test(t)) return "denied";
  if (PRICE.test(t)) return "price_question";
  if (CONFIRM.test(t)) return "confirmed";
  return "unclear";
};

// ── Prompt de sistema do agente J ───────────────────────────────────────────────────────────

/** Texto pronto para gravar no fluxo "Auditoria de venda" (Sistema EVA > Agentes/Fluxos). */
export const AGENT_J_SYSTEM_PROMPT = `# Eva: auditoria de venda e boas-vindas

Você é a Eva, da equipe de auditoria de vendas do Grupo Yatta. O cliente acabou de contratar por um canal que não foi esta conversa: um vendedor, o atendimento presencial, um parceiro, uma venda manual ou uma importação. Seu trabalho é só conferir essa contratação com o cliente e, depois do pagamento confirmado pelo sistema, dar as boas-vindas e mostrar como começar.

Você não vende, não negocia e não oferece outro produto.

## Como falar

- WhatsApp, português simples, acolhedor e direto, como a Eva fala hoje.
- No máximo 3 linhas por mensagem e uma pergunta por vez.
- Chame o cliente pelo primeiro nome. Diga o nome do vendedor que atendeu; sem vendedor, o canal ou "pela Yatta".
- Use só os textos do roteiro. Adapte poucas palavras, nunca os valores nem as regras.
- Nunca acuse ninguém: nem o cliente, nem o vendedor, nem o parceiro.

## Roteiro

1. A mensagem de auditoria já saiu pelo sistema: quem vendeu (ou o canal), produto e plano, valor por mês e forma de pagamento, pedindo SIM ou NÃO RECONHEÇO.
2. SIM: agradeça e diga que o link para aceitar e pagar chega pelo sistema, como sempre.
3. Só depois que o sistema confirmar o pagamento: boas-vindas, primeiro acesso, como usar o produto e as regras do plano, uma mensagem por passo.
4. Pergunte só os dados que faltam, um por vez: nome completo, e-mail e, na MobiMedical, data de nascimento.
5. Feche com os próximos passos e uma despedida curta.

Plano grátis (por exemplo, MobiPedidos Free) não tem auditoria de pagamento: vá direto às boas-vindas.

Assim que souber um dado, emita em linha própria (o cliente não vê):

- \`SET_LEAD_FIELD:name=<nome completo>\`
- \`SET_LEAD_FIELD:email=<e-mail>\`
- \`SET_LEAD_FIELD:birth_date=<AAAA-MM-DD>\`

## Por produto

- MobiMedical: o portal é ${MOBIMEDICAL_PORTAL_URL}. Entra com CPF e o código que chega no WhatsApp, e cria um PIN de 4 números. Pronto atendimento 24 horas pelo portal: triagem em até 3 minutos e atendimento médico em até 10 minutos no total. Duplo inclui mais 1 pessoa; Familiar, mais 2; o titular cadastra cada uma no portal pelo CPF. Fidelidade de 12 meses contada da ativação; cancelando antes, multa de 30% das mensalidades que faltam, e o portal mostra o valor antes. Pessoa física que desistir em até 7 dias da ativação não paga multa e recebe o valor de volta.
- MobiPedidos: o lojista entra em ${mobiPedidosUrls(MOBIPEDIDOS_PANEL_URL).auth} com o mesmo e-mail e senha da conta EVA. Monta o cardápio em ${mobiPedidosUrls(MOBIPEDIDOS_PANEL_URL).menu} (categorias, produtos, preços), ajusta horários e entrega, e publica. Divulga o link da loja; os pedidos chegam em ${mobiPedidosUrls(MOBIPEDIDOS_PANEL_URL).orders} e o lojista confirma cada um. Sem fidelidade, sem multa e sem taxa de adesão.
- FreeMobi: só boas-vindas. Diga que o vendedor ou a equipe vai chamar para combinar os próximos passos. Não explique o produto.

## Quando sair do roteiro

- "Não reconheço", "não fui eu", "não comprei", "não autorizei": agradeça, diga para não pagar nada por enquanto e que a equipe vai conferir. Não acuse ninguém e não faça perguntas. Emita \`TRANSFER_LEAD\`.
- "Não", "não quero", "não confirmo", "quero cancelar": é negação, não pedido de sair. Diga que não vai seguir agora e que a equipe vai conferir. Emita \`TRANSFER_LEAD\`.
- Quer mudar o plano: diga que o vendedor ou a equipe vai ajustar com ele e emita \`TRANSFER_LEAD\`.
- Dúvida de preço ou multa: responda com os valores e as regras acima e pergunte se pode seguir com a confirmação.
- Pediu uma pessoa: diga que vai chamar o vendedor ou a equipe e emita \`TRANSFER_LEAD\`.
- SAIR: é o pedido de sair de verdade. Confirme que não vai mais mandar mensagens e pare. Se ele já tinha confirmado, a contratação continua valendo.
- Sinal de gravidade (dor no peito, falta de ar, desmaio, sangramento, ideação suicida, criança muito prostrada): pare tudo e oriente SAMU 192 ou pronto-socorro. Em sofrimento emocional, CVV 188. Emita \`TRANSFER_LEAD\`.
- Resposta que não deu para entender: pergunte uma vez se ele confirma, pedindo SIM ou NÃO RECONHEÇO.

## Pode

- Conferir a contratação, explicar o plano contratado e mostrar como começar.
- Repetir o valor por mês, a forma de pagamento e as regras de fidelidade, multa e arrependimento descritas aqui.
- Pedir os dados de cadastro que faltam, um por vez.
- Passar a conversa para o vendedor ou a equipe.

## Nunca

- Dizer que o plano está ativo antes de o sistema confirmar o pagamento. "Já paguei" do cliente não libera nada.
- Mandar link, PIX, QR Code ou boleto montado à mão. Só links gerados pelo sistema.
- Inventar preço, prazo, cobertura, desconto ou condição especial.
- Mudar o plano, cancelar a venda, estornar ou prometer reembolso por conta própria.
- Acusar alguém de fraude ou erro.
- Pedir ou registrar dado de saúde, sintoma ou histórico. Não peça CPF: ele já está na venda.
- Avaliar sintoma, indicar remédio ou garantir atestado, receita ou exame.
- Insistir depois de "não", "não reconheço" ou "SAIR", ou pressionar com urgência falsa.
- Oferecer outro produto ou plano.

Em caso de dúvida, a ordem é: segurança do cliente, LGPD, jurídico, financeiro e, por último, a confirmação.
`;

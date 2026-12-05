import type {
  FieldMissionToday,
  FieldSalesToday,
  LeadCardModel,
  OpenLeadPin,
  PostsaleQueueItem,
  ProductPlan,
  ProposalView,
} from "@/lib/eva/vender/contract";

/**
 * Dados de exemplo para desenvolver e testar as telas do modo vendedor sem banco.
 * Só testes e Storybook-like; nenhuma tela de produção importa este arquivo.
 */

export const MOCK_EMPRESA_ID = "11111111-1111-4111-8111-111111111111";
export const MOCK_LEAD_ID = "22222222-2222-4222-8222-222222222222";
export const MOCK_LEAD_ID_2 = "33333333-3333-4333-8333-333333333333";

export const MOCK_PLANS: ProductPlan[] = [
  {
    productCode: "MOBIMEDICAL",
    planCode: "INDIVIDUAL",
    label: "Individual",
    detail: "só o titular",
    referenceMonthlyCents: 3990,
    customerKinds: ["PERSON"],
    needsLives: false,
  },
  {
    productCode: "MOBIMEDICAL",
    planCode: "FAMILY",
    label: "Familiar",
    detail: "titular + 2 pessoas",
    referenceMonthlyCents: 8990,
    customerKinds: ["PERSON"],
    needsLives: true,
  },
  {
    productCode: "MOBIPEDIDOS",
    planCode: "COMPLETO",
    label: "Completo",
    detail: "cardápio, pedidos e PIX",
    referenceMonthlyCents: 9990,
    customerKinds: ["PERSON", "COMPANY"],
    needsLives: false,
  },
];

export const MOCK_LEAD_CARDS: LeadCardModel[] = [
  {
    leadId: MOCK_LEAD_ID,
    contactName: "Ana Souza",
    contactNumber: "(41) 99999-0000",
    productCode: "MOBIMEDICAL",
    stageName: "Qualificado",
    queue: "transferred",
    primaryAction: "reply",
    reason: "A IA passou a conversa para você há 12 minutos.",
    dueAt: null,
    conversationId: "44444444-4444-4444-8444-444444444444",
    unread: 2,
  },
  {
    leadId: MOCK_LEAD_ID_2,
    contactName: "Restaurante Sabor da Casa",
    contactNumber: "(41) 98888-1111",
    productCode: "MOBIPEDIDOS",
    stageName: "Proposta",
    queue: "due",
    primaryAction: "send_proposal",
    reason: "Retorno marcado para hoje, 15h.",
    dueAt: "2026-11-09T18:00:00.000Z",
    conversationId: null,
    unread: 0,
  },
];

export const MOCK_PROPOSAL_SENT: ProposalView = {
  proposalId: "55555555-5555-4555-8555-555555555555",
  leadId: MOCK_LEAD_ID,
  productCode: "MOBIMEDICAL",
  planCode: "INDIVIDUAL",
  planLabel: "Individual",
  lives: 1,
  monthlyCents: 3990,
  billing: "PIX",
  status: "SENT",
  validUntil: "2026-11-16",
  nextStepText: "Proposta enviada. O cliente aceita e paga pelo portal. Nada a fazer agora.",
};

export const MOCK_POSTSALE: PostsaleQueueItem[] = [
  {
    leadId: MOCK_LEAD_ID,
    contactName: "Ana Souza",
    productCode: "MOBIMEDICAL",
    reason: "no_first_use_24h",
    detail: "Pagou ontem e ainda não fez o primeiro acesso.",
    dueAt: null,
  },
];

export const MOCK_OPEN_PINS: OpenLeadPin[] = [
  {
    leadId: MOCK_LEAD_ID,
    name: "Ana Souza",
    productCode: "MOBIMEDICAL",
    openedAt: "2026-11-09T12:00:00.000Z",
  },
];

export const MOCK_FIELD_TODAY: FieldMissionToday = {
  enabled: true,
  mission: {
    missionId: "66666666-6666-4666-8666-666666666666",
    city: "Araucária",
    state: "PR",
    teamName: "Equipe Campo 1",
    startsOn: "2026-11-09",
    endsOn: "2026-11-13",
    goalSales: 12,
    salesToday: 3,
    checkedIn: false,
    productCodes: ["MOBIMEDICAL", "MOBIPEDIDOS"],
  },
  visits: [
    {
      visitId: "77777777-7777-4777-8777-777777777777",
      leadId: MOCK_LEAD_ID,
      contactName: "Ana Souza",
      contactNumber: "(41) 99999-0000",
      address: "Rua das Flores, 120, Centro",
      windowStart: "2026-11-09T13:00:00.000Z",
      windowEnd: "2026-11-09T14:00:00.000Z",
      status: "scheduled",
    },
  ],
};

export const MOCK_FIELD_SALES: FieldSalesToday = {
  enabled: true,
  items: [
    {
      leadId: MOCK_LEAD_ID_2,
      contactName: "Padaria Pão Quente",
      productCode: "MOBIPEDIDOS",
      monthlyCents: 9990,
      status: "SENT",
    },
  ],
  commissionForecastCents: 9990,
};

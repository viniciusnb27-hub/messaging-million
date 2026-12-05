export type SellerRole = "seller" | "manager" | "admin" | "root_admin";

export type ComplianceStatus = "safe" | "attention" | "failed";

export type LeadLevelId = 0 | 1 | 2 | 3 | 4 | 5;

export type LeadAccessStatus = "blocked" | "limited" | "released";

export type ModuleStatus = "locked" | "in_progress" | "completed" | "failed";

export type LeadType =
  | "B2C individual"
  | "B2C família"
  | "B2B pequeno"
  | "B2B médio"
  | "B2B grande"
  | "Enterprise"
  | "NR-1"
  | "Especialidades"
  | "Saúde mental"
  | "Combo";

export type CriterionScores = {
  produto: number;
  preco: number;
  compliance: number;
  spin: number;
  consultiva: number;
  objecoes: number;
  comunicacao: number;
  crm: number;
};

export type Seller = {
  id: string;
  profileId?: string;
  centralUserId?: string;
  name: string;
  email: string;
  role: SellerRole;
  scoreTotal: number;
  currentLevel: LeadLevelId;
  complianceStatus: ComplianceStatus;
  dailyLeadLimit: number | "dinâmico";
  leadsAssignedToday: number;
  responseRate: number;
  conversionRate: number;
  simulationsPassed: number;
  spinSimulationPassed: boolean;
  objectionSimulationPassed: boolean;
  crmCompletionRate: number;
  complianceViolations: number;
  approved?: boolean;
  approvedAt?: string;
  approvedBy?: string;
  approvedReason?: string;
  certifiedAt?: string;
  blockedUntil?: string;
  recurringErrors: string[];
};

export type ScoreHistoryPoint = {
  week: string;
  score: number;
  simulations: number;
  compliance: number;
  conversions: number;
};

export type ScoreEvent = {
  id: string;
  sourceType: "quiz" | "simulation" | "module" | "crm" | "compliance" | "admin" | string;
  delta: number;
  scoreAfter: number;
  reason: string;
  createdAt: string;
};

export type LeaderboardEntry = {
  displayName: string;
  scoreTotal: number;
  currentLevel: LeadLevelId;
};

export type QuizErrorInsight = {
  questionId: string;
  block: QuizQuestion["block"];
  question: string;
  selectedAnswer?: string;
  correctAnswer: string;
  explanation: string;
  moduleSlug?: string;
  moduleTitle?: string;
};

export type QuizLearningInsight = {
  attemptCount: number;
  latestScore?: number;
  latestAttemptAt?: string;
  errors: QuizErrorInsight[];
  recommendedModules: Array<{
    slug: string;
    title: string;
    reason: string;
    errorCount: number;
  }>;
};

export type AdminAuditLog = {
  id: string;
  actorCentralUserId: string;
  actorName?: string;
  targetSellerId?: string;
  targetSellerName?: string;
  action: string;
  reason: string;
  metadata?: Record<string, unknown>;
  createdAt: string;
};

export type SimulationEvaluationSummary = {
  id: string;
  sellerId: string;
  sellerName?: string;
  simulationId?: string;
  simulationTitle: string;
  scoreTotal: number;
  approved: boolean;
  levelDetected: string;
  report: EvaluationReport;
  createdAt: string;
};

export type CertificationRequirement = {
  key: "product" | "price" | "compliance" | "simulation" | "crm";
  label: string;
  score: number;
  minimum: number;
  passed: boolean;
  source: string;
};

export type CertificationStatus = {
  ready: boolean;
  certifiedAt?: string;
  requirements: CertificationRequirement[];
};

export type AcademyBootstrap = {
  seller: Seller;
  sellers: Seller[];
  trainingModules: TrainingModule[];
  productPrices: ProductPrice[];
  quizQuestions: QuizQuestion[];
  simulationScenarios: SimulationScenario[];
  leads: Lead[];
  scoreHistory: ScoreHistoryPoint[];
  scoreEvents: ScoreEvent[];
  leaderboard: LeaderboardEntry[];
  quizLearning: QuizLearningInsight;
  conversations: Array<{
    id: string;
    sellerId: string;
    sellerName?: string;
    leadId?: string;
    title: string;
    scoreTotal: number;
    createdAt: string;
  }>;
  simulationEvaluations: SimulationEvaluationSummary[];
  certification: CertificationStatus;
  adminAuditLogs: AdminAuditLog[];
  adminOverview: {
    activeSellers: number;
    averageScore: number;
    complianceEvents: number;
    certifiedSellers: number;
    approvedSellers: number;
    blockedSellers: number;
    averageConversionRate: number;
    averageResponseRate: number;
  };
};

export type LeadLevel = {
  id: LeadLevelId;
  title: string;
  shortTitle: string;
  description: string;
  minScore: number;
  leadType: string;
  dailyLimit: number | "dinâmico";
  requirements: string[];
};

export type LeadAccess = {
  status: LeadAccessStatus;
  level: LeadLevel;
  typeDeLead: string;
  dailyLimit: number | "dinâmico";
  blockedReason?: string;
  missingRequirements: string[];
  nextLevel?: LeadLevel;
};

export type TrainingModule = {
  id: string;
  order: number;
  title: string;
  slug: string;
  description: string;
  objective: string;
  isEliminatory: boolean;
  requiredScore: number;
  coverType: string;
  status: ModuleStatus;
  progress: number;
  lessons: Lesson[];
  cards: string[];
  exercise: string;
  flashcards: Flashcard[];
};

export type AdminLessonProgress = {
  id: string;
  title: string;
  durationMinutes: number;
  watchedAt?: string;
};

export type AdminModuleProgress = {
  id: string;
  title: string;
  status: ModuleStatus;
  progress: number;
  completedAt?: string;
  lessons: AdminLessonProgress[];
};

export type AdminSimulationSession = {
  id: string;
  simulationId: string;
  simulationTitle: string;
  status: "started" | "in_progress" | "finished";
  startedAt: string;
  finishedAt?: string;
  messages: SimulationSessionMessage[];
  report?: EvaluationReport;
};

export type AdminConversationReview = {
  id: string;
  scoreTotal: number;
  conversationText: string;
  report?: EvaluationReport;
  createdAt: string;
};

export type AdminStudentDetail = {
  seller: Seller;
  modules: AdminModuleProgress[];
  quizAttempts: Array<{
    id: string;
    score: number;
    passed: boolean;
    complianceFailed: boolean;
    createdAt: string;
  }>;
  simulations: AdminSimulationSession[];
  conversations: AdminConversationReview[];
  scoreEvents: ScoreEvent[];
};

export type Lesson = {
  id: string;
  title: string;
  durationMinutes: number;
  content: string;
  videoEmbedUrl?: string;
};

export type Flashcard = {
  front: string;
  back: string;
  category: string;
};

export type ProductPrice = {
  id: string;
  category: "B2B" | "B2C" | "Escala" | "Avulso";
  name: string;
  price: number;
  priceLabel: string;
  notes?: string;
  minLives?: number;
};

export type QuizQuestion = {
  id: string;
  block:
    | "Produto"
    | "Preços"
    | "Compliance"
    | "SPIN Selling"
    | "Objeções"
    | "Escrita comercial"
    | "Venda consultiva"
    | "Oratória e comunicação"
    | "Análise Transacional"
    | "Fechamento";
  question: string;
  options: string[];
  correctAnswer: string;
  explanation: string;
  weight: number;
};

export type QuizResult = {
  totalScore: number;
  percentage: number;
  passed: boolean;
  complianceFailed: boolean;
  byBlock: Record<string, { correct: number; total: number; score: number }>;
  errors: string[];
};

export type SimulationScenario = {
  id: string;
  title: string;
  persona: string;
  context: string;
  pain: string;
  objections: string[];
  transactionalState: string;
  difficulty: "Inicial" | "Intermediária" | "Avançada";
  targetSkills: string[];
  openingMessage: string;
};

export type SimulationSessionMessage = {
  id: string;
  role: "user" | "assistant";
  text: string;
};

export type SimulationSessionSummary = {
  id: string;
  simulationId: string;
  simulationTitle: string;
  status: "in_progress" | "finished" | "started";
  startedAt: string;
  finishedAt?: string;
  messages: SimulationSessionMessage[];
  report?: EvaluationReport;
};

export type ComplianceRisk = {
  phrase: string;
  severity: "attention" | "critical";
  reason: string;
  safeResponse: string;
};

export type ComplianceFinding = ComplianceRisk & {
  matchedText: string;
};

export type EvaluationReport = {
  score_total: number;
  aprovado: boolean;
  nivel: string;
  scores: CriterionScores;
  erros_graves: string[];
  pontos_fortes: string[];
  pontos_a_melhorar: string[];
  feedback_para_o_vendedor: string;
  violacoes_compliance: string[];
  liberacao_de_leads: {
    status: "bloqueado" | "limitado" | "liberado";
    tipo_de_lead: string;
    limite_diario: number;
  };
  proxima_acao: string;
};

export type Lead = {
  id: string;
  name: string;
  company: string;
  type: LeadType;
  livesCount: number;
  pain: string;
  source: string;
  productInterest: string;
  leadScore: number;
  urgency: "Baixa" | "Média" | "Alta";
  isDecisionMaker: boolean;
  status: "novo" | "em atendimento" | "follow-up" | "proposta" | "ganho" | "perdido";
  assignedTo?: string;
  nextStep: string;
};

export type CrmRecord = {
  leadType: LeadType | "";
  livesCount: number | "";
  mainPain: string;
  indicatedProduct: string;
  mainObjection: string;
  presentedPrice: string;
  nextStep: string;
  followUpDate: string;
  conversationSummary: string;
};

export type GamingMode = "campaign" | "duty" | "arena" | "laboratory" | "league";

export type GameDifficulty = "guided" | "consultant";

export type SpinStage = "situation" | "problem" | "implication" | "need";

export type TransactionalState =
  | "adult"
  | "nurturing_parent"
  | "critical_parent"
  | "adapted_child"
  | "free_child";

export type GameSessionStatus = "in_progress" | "completed" | "abandoned";

export type GameClue = {
  id: string;
  title: string;
  description: string;
  fact: string;
  critical: boolean;
  position: [number, number, number];
};

export type DialogueAction = {
  id: string;
  label: string;
  response: string;
  customerResponse: string;
  spinStage?: SpinStage;
  factIds?: string[];
  confidenceDelta: number;
  patienceDelta?: number;
  compliance?: "safe" | "violation";
  promise?: string;
  confirmsNextStep?: boolean;
  identifiesDecisionMaker?: boolean;
  presentsSolution?: boolean;
  handlesObjection?: boolean;
  communication: "consultive" | "rushed" | "safe";
  transactionalState: TransactionalState;
};

export type GameMissionDefinition = {
  externalId: string;
  version: number;
  title: string;
  district: string;
  description: string;
  estimatedMinutes: number;
  openingMessage: string;
  contact: {
    name: string;
    role: string;
    company: string;
  };
  clues: GameClue[];
  dialogueActions: DialogueAction[];
  objectives: string[];
  spinTargets: Record<SpinStage, number>;
  recommendedContent: Array<{
    moduleSlug: string;
    title: string;
    reason: string;
    tags: string[];
  }>;
  assetManifestId: string;
};

export type DialogueMoment = {
  actionId: string;
  sellerMessage: string;
  customerMessage: string;
  confidenceAfter: number;
  complianceStatus: "safe" | "attention" | "failed";
};

export type GameMissionState = {
  discoveredClueIds: string[];
  selectedActionIds: string[];
  spinStages: SpinStage[];
  discoveredFactIds: string[];
  promisesHeard: string[];
  confidence: number;
  patience: number;
  interest: number;
  transactionalState: TransactionalState;
  complianceStatus: "safe" | "attention" | "failed";
  decisionMakerIdentified: boolean;
  solutionPresented: boolean;
  nextStepConfirmed: boolean;
  dialogueMoments: DialogueMoment[];
};

export type ScoreBreakdown = {
  diagnosisAndSpin: number;
  solutionFit: number;
  communication: number;
  objections: number;
  compliance: number;
  nextStep: number;
  total: number;
  cappedByCompliance: boolean;
};

export type GameSession = {
  id: string;
  missionExternalId: string;
  missionTitle: string;
  missionVersion: number;
  missionDefinition: GameMissionDefinition;
  mode: GamingMode;
  difficulty: GameDifficulty;
  status: GameSessionStatus;
  state: GameMissionState;
  scoreTotal?: number;
  xpEarned?: number;
  startedAt: string;
  lastActivityAt: string;
  finishedAt?: string;
};

export type GameMissionEvaluation = {
  scoreTotal: number;
  scoreBreakdown: ScoreBreakdown;
  successful: boolean;
  strengths: string[];
  improvements: string[];
  complianceFindings: string[];
  criticalMoments: string[];
  discoveredFacts: string[];
  spinStages: SpinStage[];
  recommendations: Array<{
    moduleSlug: string;
    title: string;
    reason: string;
  }>;
  competencyScores: Record<string, number>;
  achievementIds: string[];
  xpEarned: number;
};

export type GamePracticeMode = Exclude<GamingMode, "campaign" | "league">;

export type GamePracticeChoice = {
  id: string;
  label: string;
  correct: boolean;
  feedback: string;
};

export type GamePracticeChallenge = {
  id: string;
  mode: GamePracticeMode;
  title: string;
  context: string;
  prompt: string;
  competency: string;
  choices: GamePracticeChoice[];
  explanation: string;
};

export type GamePracticeResult = {
  challengeId: string;
  correct: boolean;
  score: number;
  xpEarned: number;
  feedback: string;
  explanation: string;
  competency: string;
};

export type GameAchievement = {
  id: string;
  title: string;
  description: string;
  earnedAt?: string;
};

export type GameProfileSummary = {
  totalXp: number;
  careerTitle: string;
  preferredMode: GameDifficulty | "essential";
  qualityPreference: "auto" | "high" | "balanced" | "economy";
  leaderboardOptIn: boolean;
};

export type GamingHubData = {
  missions: Array<{
    externalId: string;
    title: string;
    district: string;
    description: string;
    estimatedMinutes: number;
    completed: boolean;
    bestScore?: number;
  }>;
  competencyScores: Record<string, number>;
  totalXp: number;
  profile: GameProfileSummary;
  achievements: GameAchievement[];
  practiceStats: Record<GamePracticeMode, { attempted: number; completed: number; total: number }>;
  recentSessions: Array<Pick<GameSession, "id" | "missionExternalId" | "missionTitle" | "status" | "scoreTotal" | "startedAt" | "lastActivityAt" | "finishedAt">>;
  leaderboard: Array<{ position: number; name: string; totalXp: number; careerTitle: string }>;
};

import "server-only";

import { createHash } from "node:crypto";
import type { PoolClient } from "pg";
import type { AcademySession } from "@/lib/auth/central-types";
import { isAcademyDatabaseConfigured, query, transaction } from "@/lib/db/client";
import { getSellerForSession } from "@/lib/repositories/academy-repository";
import { gameMissions, getMissionDefinition } from "@/features/mobimedical/gaming/mission-definition";
import { gameMissionDefinitionSchema } from "@/features/mobimedical/gaming/mission-schema";
import { evaluatePracticeAnswer, getCareerTitle } from "@/features/mobimedical/gaming/practice-engine";
import { getPracticeChallenge, practiceChallengeTotals } from "@/features/mobimedical/gaming/practice-content";
import { gameAchievementCatalog } from "@/features/mobimedical/gaming/progression-content";
import {
  applyMissionAction,
  createInitialMissionState,
  type MissionActionInput,
  type MissionTransition,
} from "@/features/mobimedical/gaming/mission-engine";
import type {
  GameAchievement,
  GameDifficulty,
  GameMissionEvaluation,
  GameMissionState,
  GamePracticeMode,
  GamePracticeResult,
  GameProfileSummary,
  GameSession,
  GamingHubData,
  GamingMode,
} from "@/features/mobimedical/gaming/types";

type MissionRow = {
  id: string;
  external_id: string;
  title: string;
  district: string;
  description: string;
  version: number;
  definition_json: unknown;
};

type SessionRow = MissionRow & {
  session_id: string;
  mode: GamingMode;
  difficulty: GameDifficulty;
  status: GameSession["status"];
  checkpoint_json: unknown;
  evaluation_json: unknown;
  score_total: number | null;
  xp_earned: number;
  started_at: Date | string;
  last_activity_at: Date | string;
  finished_at: Date | string | null;
};

type StoredEventResult = {
  session: GameSession;
  feedback: string;
  customerResponse?: string;
  evaluation?: GameMissionEvaluation;
};

export type LocalGameCheckpoint = {
  discoveredClueIds: string[];
  selectedActionIds: string[];
};

type MemoryProfile = {
  totalXp: number;
  preferredMode: GameProfileSummary["preferredMode"];
  qualityPreference: GameProfileSummary["qualityPreference"];
  leaderboardOptIn: boolean;
  achievementIds: Set<string>;
  practice: Array<{ challengeId: string; mode: GamePracticeMode; correct: boolean; competency: string }>;
};

type GamingMemoryStore = {
  sessions: Map<string, { sellerId: string; session: GameSession }>;
  progress: Map<string, { bestScore: number; totalXp: number; completed: boolean; competencies: Record<string, number> }>;
  eventResults: Map<string, StoredEventResult>;
  profiles: Map<string, MemoryProfile>;
};

const gamingProcess = process as NodeJS.Process & { __yattaAcademyGamingMemory?: GamingMemoryStore };
const gamingMemory: GamingMemoryStore = gamingProcess.__yattaAcademyGamingMemory ?? {
  sessions: new Map(),
  progress: new Map(),
  eventResults: new Map(),
  profiles: new Map(),
};
gamingProcess.__yattaAcademyGamingMemory = gamingMemory;

const memorySessions = gamingMemory.sessions;
const memoryProgress = gamingMemory.progress;
const memoryEventResults = gamingMemory.eventResults;
const memoryProfiles = gamingMemory.profiles;

function asRecord(value: unknown): Record<string, unknown> {
  if (typeof value === "object" && value !== null && !Array.isArray(value)) return value as Record<string, unknown>;
  if (typeof value === "string") {
    try {
      return asRecord(JSON.parse(value));
    } catch {
      return {};
    }
  }
  return {};
}

function asStringArray(value: unknown) {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
}

function deserializeState(value: unknown): GameMissionState {
  const record = asRecord(value);
  const complianceStatus = record.complianceStatus;
  const transactionalState = record.transactionalState;
  return {
    discoveredClueIds: asStringArray(record.discoveredClueIds),
    selectedActionIds: asStringArray(record.selectedActionIds),
    spinStages: asStringArray(record.spinStages).filter((stage): stage is GameMissionState["spinStages"][number] => ["situation", "problem", "implication", "need"].includes(stage)),
    discoveredFactIds: asStringArray(record.discoveredFactIds),
    promisesHeard: asStringArray(record.promisesHeard),
    confidence: typeof record.confidence === "number" ? record.confidence : 40,
    patience: typeof record.patience === "number" ? record.patience : 75,
    interest: typeof record.interest === "number" ? record.interest : 35,
    transactionalState: ["adult", "nurturing_parent", "critical_parent", "adapted_child", "free_child"].includes(String(transactionalState))
      ? transactionalState as GameMissionState["transactionalState"]
      : "adult",
    complianceStatus: complianceStatus === "safe" || complianceStatus === "failed" ? complianceStatus : "attention",
    decisionMakerIdentified: record.decisionMakerIdentified === true,
    solutionPresented: record.solutionPresented === true,
    nextStepConfirmed: record.nextStepConfirmed === true,
    dialogueMoments: Array.isArray(record.dialogueMoments)
      ? record.dialogueMoments.filter((moment): moment is GameMissionState["dialogueMoments"][number] => typeof moment === "object" && moment !== null)
      : [],
  };
}

function toIso(value: Date | string | null | undefined) {
  return value ? new Date(value).toISOString() : undefined;
}

function missionDefinitionFromRow(row: MissionRow) {
  const parsed = gameMissionDefinitionSchema.safeParse(row.definition_json);
  if (parsed.success) return parsed.data;
  const fallback = getMissionDefinition(row.external_id);
  if (fallback) return { ...fallback, version: row.version };
  throw new Error(`A versão ${row.version} da missão ${row.external_id} está inválida.`);
}

function toSession(row: SessionRow): GameSession {
  const missionDefinition = missionDefinitionFromRow(row);
  return {
    id: row.session_id,
    missionExternalId: row.external_id,
    missionTitle: row.title,
    missionVersion: row.version,
    missionDefinition,
    mode: row.mode,
    difficulty: row.difficulty,
    status: row.status,
    state: deserializeState(row.checkpoint_json),
    scoreTotal: row.score_total ?? undefined,
    xpEarned: row.xp_earned,
    startedAt: toIso(row.started_at) ?? new Date().toISOString(),
    lastActivityAt: toIso(row.last_activity_at) ?? toIso(row.started_at) ?? new Date().toISOString(),
    finishedAt: toIso(row.finished_at),
  };
}

async function sellerIdForSession(session: AcademySession) {
  if (!isAcademyDatabaseConfigured()) return session.user.id;
  const seller = await getSellerForSession(session);
  if (!seller) throw new Error("Vendedor Academy não encontrado para a sessão atual.");
  return seller.id;
}

function memoryProfileFor(sellerId: string) {
  const existing = memoryProfiles.get(sellerId);
  if (existing) return existing;
  const created: MemoryProfile = {
    totalXp: 0,
    preferredMode: "guided",
    qualityPreference: "auto",
    leaderboardOptIn: false,
    achievementIds: new Set(),
    practice: [],
  };
  memoryProfiles.set(sellerId, created);
  return created;
}

async function ensureGameProfile(sellerId: string, client?: PoolClient) {
  const sql = `INSERT INTO game_profiles (seller_id) VALUES ($1)
               ON CONFLICT (seller_id) DO NOTHING`;
  if (client) await client.query(sql, [sellerId]);
  else await query(sql, [sellerId]);
}

async function ensureMissionCatalog() {
  if (!isAcademyDatabaseConfigured()) return;
  for (const mission of gameMissions) {
    const definition = JSON.stringify(mission);
    const contentHash = createHash("sha256").update(definition).digest("hex");
    await query(
      `INSERT INTO game_missions
         (external_id, company_id, title, district, description, version, status, definition_json, content_hash, published_at)
       VALUES ($1, 'mobimedical', $2, $3, $4, $5, 'published', $6::jsonb, $7, now())
       ON CONFLICT (external_id, version) DO UPDATE SET
         title = EXCLUDED.title,
         district = EXCLUDED.district,
         description = EXCLUDED.description,
         definition_json = EXCLUDED.definition_json,
         content_hash = EXCLUDED.content_hash
       WHERE game_missions.content_hash IS NULL`,
      [mission.externalId, mission.title, mission.district, mission.description, mission.version, definition, contentHash]
    );
  }
}

async function recordAnalytics(
  client: PoolClient,
  sellerId: string,
  eventName: string,
  metadata: Record<string, unknown> = {},
  sessionId?: string
) {
  await client.query(
    `INSERT INTO game_analytics_events (seller_id, session_id, event_name, metadata)
     VALUES ($1, $2, $3, $4::jsonb)`,
    [sellerId, sessionId ?? null, eventName, JSON.stringify(metadata)]
  );
}

function memoryProgressKey(sellerId: string, missionExternalId: string) {
  return `${sellerId}:${missionExternalId}`;
}

function emptyPracticeStats(): GamingHubData["practiceStats"] {
  return {
    duty: { attempted: 0, completed: 0, total: practiceChallengeTotals.duty },
    arena: { attempted: 0, completed: 0, total: practiceChallengeTotals.arena },
    laboratory: { attempted: 0, completed: 0, total: practiceChallengeTotals.laboratory },
  };
}

function rebuildLocalCheckpoint(missionExternalId: string, checkpoint?: LocalGameCheckpoint) {
  const definition = getMissionDefinition(missionExternalId);
  if (!definition || !checkpoint) return createInitialMissionState();
  let state = createInitialMissionState();
  for (const clueId of checkpoint.discoveredClueIds) {
    if (definition.clues.some((clue) => clue.id === clueId)) state = applyMissionAction(state, { type: "inspect", clueId }, definition).state;
  }
  for (const actionId of checkpoint.selectedActionIds) {
    if (definition.dialogueActions.some((action) => action.id === actionId)) state = applyMissionAction(state, { type: "dialogue", actionId }, definition).state;
  }
  return state;
}

export async function getGamingHubForSession(session: AcademySession, trackHubView = false): Promise<GamingHubData> {
  const sellerId = await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) {
    const profile = memoryProfileFor(sellerId);
    const practiceStats = emptyPracticeStats();
    for (const mode of Object.keys(practiceStats) as GamePracticeMode[]) {
      const attempts = profile.practice.filter((attempt) => attempt.mode === mode);
      practiceStats[mode].attempted = new Set(attempts.map((attempt) => attempt.challengeId)).size;
      practiceStats[mode].completed = new Set(attempts.filter((attempt) => attempt.correct).map((attempt) => attempt.challengeId)).size;
    }
    return {
      missions: gameMissions.map((mission) => {
        const progress = memoryProgress.get(memoryProgressKey(sellerId, mission.externalId));
        return {
          externalId: mission.externalId,
          title: mission.title,
          district: mission.district,
          description: mission.description,
          estimatedMinutes: mission.estimatedMinutes,
          completed: progress?.completed ?? false,
          bestScore: progress?.bestScore,
        };
      }),
      competencyScores: Object.assign({}, ...[...memoryProgress.entries()]
        .filter(([key]) => key.startsWith(`${sellerId}:`))
        .map(([, progress]) => progress.competencies)),
      totalXp: profile.totalXp,
      profile: {
        totalXp: profile.totalXp,
        careerTitle: getCareerTitle(profile.totalXp),
        preferredMode: profile.preferredMode,
        qualityPreference: profile.qualityPreference,
        leaderboardOptIn: profile.leaderboardOptIn,
      },
      achievements: gameAchievementCatalog.filter((achievement) => profile.achievementIds.has(achievement.id)),
      practiceStats,
      recentSessions: [...memorySessions.values()]
        .filter((stored) => stored.sellerId === sellerId)
        .sort((left, right) => right.session.lastActivityAt.localeCompare(left.session.lastActivityAt))
        .slice(0, 6)
        .map(({ session: gameSession }) => ({
          id: gameSession.id,
          missionExternalId: gameSession.missionExternalId,
          missionTitle: gameSession.missionTitle,
          status: gameSession.status,
          scoreTotal: gameSession.scoreTotal,
          startedAt: gameSession.startedAt,
          lastActivityAt: gameSession.lastActivityAt,
          finishedAt: gameSession.finishedAt,
        })),
      leaderboard: [],
    };
  }

  await ensureMissionCatalog();
  await ensureGameProfile(sellerId);
  const [missionsResult, profileResult, progressResult, practiceResult, achievementsResult, recentResult, leaderboardResult] = await Promise.all([
    query<MissionRow & { best_score: number | null; completed_at: Date | string | null }>(
      `SELECT m.id, m.external_id, m.title, m.district, m.description, m.version, m.definition_json,
              p.best_score, p.completed_at
       FROM game_missions m
       LEFT JOIN seller_game_mission_progress p ON p.mission_id = m.id AND p.seller_id = $1
       WHERE m.status = 'published'
       ORDER BY m.created_at ASC`,
      [sellerId]
    ),
    query<{ total_xp: number; preferred_mode: GameProfileSummary["preferredMode"]; quality_preference: GameProfileSummary["qualityPreference"]; leaderboard_opt_in: boolean }>(
      `SELECT total_xp, preferred_mode, quality_preference, leaderboard_opt_in
       FROM game_profiles WHERE seller_id = $1`,
      [sellerId]
    ),
    query<{ competency_scores_json: unknown }>(
      `SELECT competency_scores_json FROM seller_game_mission_progress WHERE seller_id = $1`,
      [sellerId]
    ),
    query<{ mode: GamePracticeMode; challenge_id: string; correct: boolean; competency: string }>(
      `SELECT mode, challenge_id, correct, competency
       FROM game_practice_attempts WHERE seller_id = $1`,
      [sellerId]
    ),
    query<GameAchievement>(
      `SELECT a.id, a.title, a.description, sa.earned_at AS "earnedAt"
       FROM seller_game_achievements sa
       JOIN game_achievements a ON a.id = sa.achievement_id
       WHERE sa.seller_id = $1
       ORDER BY sa.earned_at DESC`,
      [sellerId]
    ),
    query<SessionRow>(
      `SELECT s.id AS session_id, s.mode, s.difficulty, s.status, s.checkpoint_json, s.evaluation_json,
              s.score_total, s.xp_earned, s.started_at, s.last_activity_at, s.finished_at,
              m.id, m.external_id, m.title, m.district, m.description, m.version, m.definition_json
       FROM game_sessions s
       JOIN game_missions m ON m.id = s.mission_id
       WHERE s.seller_id = $1
       ORDER BY s.last_activity_at DESC LIMIT 6`,
      [sellerId]
    ),
    query<{ name: string; total_xp: number }>(
      `SELECT p.name, gp.total_xp
       FROM game_profiles gp
       JOIN sellers s ON s.id = gp.seller_id
       JOIN profiles p ON p.id = s.profile_id
       WHERE gp.leaderboard_opt_in = true
         AND p.central_user_id NOT LIKE 'e2e-%'
       ORDER BY gp.total_xp DESC, p.name ASC
       LIMIT 10`
    ),
  ]);

  const competencyScores: Record<string, number> = {};
  for (const row of progressResult.rows) {
    for (const [competency, score] of Object.entries(asRecord(row.competency_scores_json))) {
      if (typeof score === "number") competencyScores[competency] = Math.max(competencyScores[competency] ?? 0, score);
    }
  }
  for (const attempt of practiceResult.rows.filter((row) => row.correct)) {
    competencyScores[attempt.competency] = Math.max(competencyScores[attempt.competency] ?? 0, 100);
  }
  const practiceStats = emptyPracticeStats();
  for (const mode of Object.keys(practiceStats) as GamePracticeMode[]) {
    const attempts = practiceResult.rows.filter((row) => row.mode === mode);
    practiceStats[mode].attempted = new Set(attempts.map((attempt) => attempt.challenge_id)).size;
    practiceStats[mode].completed = new Set(attempts.filter((attempt) => attempt.correct).map((attempt) => attempt.challenge_id)).size;
  }
  const profileRow = profileResult.rows[0];
  const totalXp = Number(profileRow?.total_xp ?? 0);

  if (trackHubView) {
    await query(
      `INSERT INTO game_analytics_events (seller_id, event_name, metadata)
       VALUES ($1, 'game_hub_viewed', '{}'::jsonb)`,
      [sellerId]
    );
  }

  return {
    missions: missionsResult.rows.map((mission) => {
      const definition = missionDefinitionFromRow(mission);
      return {
        externalId: mission.external_id,
        title: mission.title,
        district: mission.district,
        description: mission.description,
        estimatedMinutes: definition.estimatedMinutes,
        completed: Boolean(mission.completed_at),
        bestScore: mission.best_score ?? undefined,
      };
    }),
    competencyScores,
    totalXp,
    profile: {
      totalXp,
      careerTitle: getCareerTitle(totalXp),
      preferredMode: profileRow?.preferred_mode ?? "guided",
      qualityPreference: profileRow?.quality_preference ?? "auto",
      leaderboardOptIn: profileRow?.leaderboard_opt_in ?? false,
    },
    achievements: achievementsResult.rows,
    practiceStats,
    recentSessions: recentResult.rows.map((row) => {
      const gameSession = toSession(row);
      return {
        id: gameSession.id,
        missionExternalId: gameSession.missionExternalId,
        missionTitle: gameSession.missionTitle,
        status: gameSession.status,
        scoreTotal: gameSession.scoreTotal,
        startedAt: gameSession.startedAt,
        lastActivityAt: gameSession.lastActivityAt,
        finishedAt: gameSession.finishedAt,
      };
    }),
    leaderboard: leaderboardResult.rows.map((row, index) => ({
      position: index + 1,
      name: row.name,
      totalXp: Number(row.total_xp),
      careerTitle: getCareerTitle(Number(row.total_xp)),
    })),
  };
}

async function findSession(client: PoolClient, sellerId: string, sessionId: string, lock = false) {
  const result = await client.query<SessionRow>(
    `SELECT s.id AS session_id, s.mode, s.difficulty, s.status, s.checkpoint_json, s.evaluation_json,
            s.score_total, s.xp_earned, s.started_at, s.last_activity_at, s.finished_at,
            m.id, m.external_id, m.title, m.district, m.description, m.version, m.definition_json
     FROM game_sessions s
     JOIN game_missions m ON m.id = s.mission_id
     WHERE s.id = $1 AND s.seller_id = $2
     ${lock ? "FOR UPDATE OF s" : ""}`,
    [sessionId, sellerId]
  );
  return result.rows[0] ?? null;
}

export async function getPublishedGameMission(session: AcademySession, missionExternalId: string) {
  await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) return getMissionDefinition(missionExternalId);
  await ensureMissionCatalog();
  const result = await query<MissionRow>(
    `SELECT id, external_id, title, district, description, version, definition_json
     FROM game_missions
     WHERE external_id = $1 AND status = 'published'
     LIMIT 1`,
    [missionExternalId]
  );
  return result.rows[0] ? missionDefinitionFromRow(result.rows[0]) : null;
}

export async function createOrResumeGameSession(
  session: AcademySession,
  missionExternalId: string,
  mode: GamingMode = "campaign",
  difficulty: GameDifficulty = "guided",
  localCheckpoint?: LocalGameCheckpoint
) {
  const sellerId = await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) {
    const definition = getMissionDefinition(missionExternalId);
    if (!definition) throw new Error("Missão indisponível.");
    const existing = [...memorySessions.values()].find((stored) => stored.sellerId === sellerId
      && stored.session.missionExternalId === missionExternalId
      && stored.session.status === "in_progress");
    if (existing) {
      const restoredState = rebuildLocalCheckpoint(missionExternalId, localCheckpoint);
      const restoredCount = restoredState.discoveredClueIds.length + restoredState.selectedActionIds.length;
      const currentCount = existing.session.state.discoveredClueIds.length + existing.session.state.selectedActionIds.length;
      if (restoredCount > currentCount) existing.session = { ...existing.session, state: restoredState, lastActivityAt: new Date().toISOString() };
      return existing.session;
    }
    const now = new Date().toISOString();
    const created: GameSession = {
      id: crypto.randomUUID(),
      missionExternalId,
      missionTitle: definition.title,
      missionVersion: definition.version,
      missionDefinition: definition,
      mode,
      difficulty,
      status: "in_progress",
      state: rebuildLocalCheckpoint(missionExternalId, localCheckpoint),
      startedAt: now,
      lastActivityAt: now,
    };
    memorySessions.set(created.id, { sellerId, session: created });
    return created;
  }

  await ensureMissionCatalog();
  return transaction(async (client) => {
    await ensureGameProfile(sellerId, client);
    const existing = await client.query<SessionRow>(
      `SELECT s.id AS session_id, s.mode, s.difficulty, s.status, s.checkpoint_json, s.evaluation_json,
              s.score_total, s.xp_earned, s.started_at, s.last_activity_at, s.finished_at,
              m.id, m.external_id, m.title, m.district, m.description, m.version, m.definition_json
       FROM game_sessions s
       JOIN game_missions m ON m.id = s.mission_id
       WHERE s.seller_id = $1 AND m.external_id = $2 AND s.status = 'in_progress'
       ORDER BY s.started_at DESC LIMIT 1 FOR UPDATE OF s`,
      [sellerId, missionExternalId]
    );
    if (existing.rows[0]) return toSession(existing.rows[0]);
    const mission = await client.query<MissionRow>(
      `SELECT id, external_id, title, district, description, version, definition_json
       FROM game_missions
       WHERE external_id = $1 AND status = 'published'
       LIMIT 1`,
      [missionExternalId]
    );
    if (!mission.rows[0]) throw new Error("Missão indisponível.");
    const inserted = await client.query<{ id: string }>(
      `INSERT INTO game_sessions (seller_id, mission_id, mode, difficulty, checkpoint_json)
       VALUES ($1, $2, $3, $4, $5::jsonb) RETURNING id`,
      [sellerId, mission.rows[0].id, mode, difficulty, JSON.stringify(createInitialMissionState())]
    );
    await recordAnalytics(client, sellerId, "mission_started", { missionExternalId, missionVersion: mission.rows[0].version, difficulty }, inserted.rows[0].id);
    const created = await findSession(client, sellerId, inserted.rows[0].id);
    if (!created) throw new Error("Não foi possível iniciar a missão.");
    return toSession(created);
  });
}

export async function getGameSessionForSession(session: AcademySession, sessionId: string) {
  const sellerId = await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) {
    const stored = memorySessions.get(sessionId);
    return stored?.sellerId === sellerId ? stored.session : null;
  }
  const result = await query<SessionRow>(
    `SELECT s.id AS session_id, s.mode, s.difficulty, s.status, s.checkpoint_json, s.evaluation_json,
            s.score_total, s.xp_earned, s.started_at, s.last_activity_at, s.finished_at,
            m.id, m.external_id, m.title, m.district, m.description, m.version, m.definition_json
     FROM game_sessions s JOIN game_missions m ON m.id = s.mission_id
     WHERE s.id = $1 AND s.seller_id = $2`,
    [sessionId, sellerId]
  );
  return result.rows[0] ? toSession(result.rows[0]) : null;
}

function resultForTransition(gameSession: GameSession, transition: MissionTransition): StoredEventResult {
  return {
    session: gameSession,
    feedback: transition.feedback,
    customerResponse: transition.customerResponse,
    evaluation: transition.evaluation,
  };
}

async function persistAchievements(
  client: PoolClient,
  sellerId: string,
  sessionId: string,
  achievementIds: string[]
) {
  for (const achievementId of achievementIds) {
    await client.query(
      `INSERT INTO seller_game_achievements (seller_id, achievement_id, source_session_id)
       VALUES ($1, $2, $3)
       ON CONFLICT (seller_id, achievement_id) DO NOTHING`,
      [sellerId, achievementId, sessionId]
    );
  }
}

async function persistCompletion(
  client: PoolClient,
  sellerId: string,
  sessionId: string,
  missionId: string,
  evaluation: GameMissionEvaluation
) {
  const existing = await client.query<{ best_score: number }>(
    `SELECT best_score FROM seller_game_mission_progress WHERE seller_id = $1 AND mission_id = $2 FOR UPDATE`,
    [sellerId, missionId]
  );
  const previousBest = Number(existing.rows[0]?.best_score ?? 0);
  const earnedXp = evaluation.scoreTotal > previousBest ? evaluation.xpEarned : 0;
  await client.query(
    `INSERT INTO seller_game_mission_progress
       (seller_id, mission_id, attempts, best_score, total_xp, competency_scores_json, completed_at)
     VALUES ($1, $2, 1, $3, $4, $5::jsonb, now())
     ON CONFLICT (seller_id, mission_id) DO UPDATE SET
       attempts = seller_game_mission_progress.attempts + 1,
       best_score = GREATEST(seller_game_mission_progress.best_score, EXCLUDED.best_score),
       total_xp = seller_game_mission_progress.total_xp + $4,
       competency_scores_json = EXCLUDED.competency_scores_json,
       completed_at = now()`,
    [sellerId, missionId, evaluation.scoreTotal, earnedXp, JSON.stringify(evaluation.competencyScores)]
  );
  await client.query(
    `INSERT INTO game_profiles (seller_id, total_xp) VALUES ($1, $2)
     ON CONFLICT (seller_id) DO UPDATE SET total_xp = game_profiles.total_xp + EXCLUDED.total_xp`,
    [sellerId, earnedXp]
  );
  await persistAchievements(client, sellerId, sessionId, evaluation.achievementIds);
  return earnedXp;
}

function analyticsEventForAction(input: MissionActionInput, transition: MissionTransition) {
  if (input.type === "inspect") return "clue_inspected";
  if (input.type === "complete") return "mission_completed";
  if (transition.state.complianceStatus === "failed") return "critical_compliance_error";
  const action = transition.state.dialogueMoments.at(-1);
  return action ? `dialogue_${action.actionId}` : "dialogue_action";
}

export async function applyGameMissionAction(
  session: AcademySession,
  sessionId: string,
  input: MissionActionInput,
  idempotencyKey: string
) {
  const sellerId = await sellerIdForSession(session);
  const eventKey = `${sessionId}:${idempotencyKey}`;
  if (!isAcademyDatabaseConfigured()) {
    const duplicate = memoryEventResults.get(eventKey);
    if (duplicate) return duplicate;
    const stored = memorySessions.get(sessionId);
    if (!stored || stored.sellerId !== sellerId) throw new Error("Sessão de jogo não encontrada.");
    if (stored.session.status !== "in_progress") throw new Error("Esta missão já foi concluída.");
    const transition = applyMissionAction(stored.session.state, input, stored.session.missionDefinition);
    const now = new Date().toISOString();
    let nextSession: GameSession = {
      ...stored.session,
      state: transition.state,
      lastActivityAt: now,
      ...(transition.evaluation ? { status: "completed", scoreTotal: transition.evaluation.scoreTotal, finishedAt: now } : {}),
    };
    memorySessions.set(sessionId, { sellerId, session: nextSession });
    if (transition.evaluation) {
      const key = memoryProgressKey(sellerId, nextSession.missionExternalId);
      const previous = memoryProgress.get(key) ?? { bestScore: 0, totalXp: 0, completed: false, competencies: {} };
      const earnedXp = transition.evaluation.scoreTotal > previous.bestScore ? transition.evaluation.xpEarned : 0;
      memoryProgress.set(key, {
        bestScore: Math.max(previous.bestScore, transition.evaluation.scoreTotal),
        totalXp: previous.totalXp + earnedXp,
        completed: true,
        competencies: transition.evaluation.competencyScores,
      });
      const profile = memoryProfileFor(sellerId);
      profile.totalXp += earnedXp;
      transition.evaluation.achievementIds.forEach((id) => profile.achievementIds.add(id));
      nextSession = { ...nextSession, xpEarned: earnedXp };
      memorySessions.set(sessionId, { sellerId, session: nextSession });
    }
    const result = resultForTransition(nextSession, transition);
    memoryEventResults.set(eventKey, result);
    return result;
  }

  return transaction(async (client) => {
    const row = await findSession(client, sellerId, sessionId, true);
    if (!row) throw new Error("Sessão de jogo não encontrada.");
    const duplicate = await client.query<{ result_json: unknown }>(
      `SELECT result_json FROM game_session_events WHERE session_id = $1 AND idempotency_key = $2`,
      [sessionId, idempotencyKey]
    );
    if (duplicate.rows[0]) return asRecord(duplicate.rows[0].result_json) as unknown as StoredEventResult;
    if (row.status !== "in_progress") throw new Error("Esta missão já foi concluída.");

    const definition = missionDefinitionFromRow(row);
    const transition = applyMissionAction(deserializeState(row.checkpoint_json), input, definition);
    const evaluation = transition.evaluation;
    const updated = await client.query<SessionRow>(
      `UPDATE game_sessions
       SET checkpoint_json = $3::jsonb,
           checkpoint_version = checkpoint_version + 1,
           last_activity_at = now(),
           status = CASE WHEN $4::boolean THEN 'completed' ELSE status END,
           score_total = CASE WHEN $4::boolean THEN $5 ELSE score_total END,
           evaluation_json = CASE WHEN $4::boolean THEN $6::jsonb ELSE evaluation_json END,
           finished_at = CASE WHEN $4::boolean THEN now() ELSE finished_at END
       WHERE id = $1 AND seller_id = $2
       RETURNING id AS session_id, mode, difficulty, status, checkpoint_json, evaluation_json,
         score_total, xp_earned, started_at, last_activity_at, finished_at,
         (SELECT id FROM game_missions WHERE id = game_sessions.mission_id) AS id,
         (SELECT external_id FROM game_missions WHERE id = game_sessions.mission_id) AS external_id,
         (SELECT title FROM game_missions WHERE id = game_sessions.mission_id) AS title,
         (SELECT district FROM game_missions WHERE id = game_sessions.mission_id) AS district,
         (SELECT description FROM game_missions WHERE id = game_sessions.mission_id) AS description,
         (SELECT version FROM game_missions WHERE id = game_sessions.mission_id) AS version,
         (SELECT definition_json FROM game_missions WHERE id = game_sessions.mission_id) AS definition_json`,
      [sessionId, sellerId, JSON.stringify(transition.state), Boolean(evaluation), evaluation?.scoreTotal ?? null, JSON.stringify(evaluation ?? null)]
    );
    let nextSession = toSession(updated.rows[0]);
    if (evaluation) {
      const earnedXp = await persistCompletion(client, sellerId, sessionId, row.id, evaluation);
      await client.query(`UPDATE game_sessions SET xp_earned = $3 WHERE id = $1 AND seller_id = $2`, [sessionId, sellerId, earnedXp]);
      nextSession = { ...nextSession, xpEarned: earnedXp };
    }
    const result = resultForTransition(nextSession, transition);
    const sequenceResult = await client.query<{ sequence: number }>(
      `SELECT COALESCE(MAX(sequence), 0) + 1 AS sequence FROM game_session_events WHERE session_id = $1`,
      [sessionId]
    );
    await client.query(
      `INSERT INTO game_session_events (session_id, sequence, action_type, idempotency_key, payload_json, result_json)
       VALUES ($1, $2, $3, $4, $5::jsonb, $6::jsonb)`,
      [sessionId, Number(sequenceResult.rows[0]?.sequence ?? 1), input.type, idempotencyKey, JSON.stringify(input), JSON.stringify(result)]
    );
    await recordAnalytics(client, sellerId, analyticsEventForAction(input, transition), {
      missionExternalId: row.external_id,
      missionVersion: row.version,
      actionType: input.type,
    }, sessionId);
    return result;
  });
}

export async function submitGamePracticeAnswer(
  session: AcademySession,
  challengeId: string,
  choiceId: string
): Promise<GamePracticeResult> {
  const sellerId = await sellerIdForSession(session);
  const challenge = getPracticeChallenge(challengeId);
  if (!challenge) throw new Error("Desafio de prática não encontrado.");
  const evaluation = evaluatePracticeAnswer(challengeId, choiceId);
  if (!isAcademyDatabaseConfigured()) {
    const profile = memoryProfileFor(sellerId);
    const previous = profile.practice.filter((attempt) => attempt.challengeId === challengeId);
    const hadCorrect = previous.some((attempt) => attempt.correct);
    const xpEarned = hadCorrect ? 0 : evaluation.correct ? (previous.length ? 15 : 20) : previous.length ? 0 : 5;
    profile.practice.push({ challengeId, mode: challenge.mode, correct: evaluation.correct, competency: evaluation.competency });
    profile.totalXp += xpEarned;
    const completed = new Set(profile.practice.filter((attempt) => attempt.mode === challenge.mode && attempt.correct).map((attempt) => attempt.challengeId)).size;
    if (completed === practiceChallengeTotals[challenge.mode]) {
      profile.achievementIds.add(challenge.mode === "duty" ? "duty-complete" : challenge.mode === "arena" ? "objection-decoder" : "solution-architect");
    }
    return { ...evaluation, xpEarned };
  }

  return transaction(async (client) => {
    await ensureGameProfile(sellerId, client);
    const previous = await client.query<{ correct: boolean }>(
      `SELECT correct FROM game_practice_attempts WHERE seller_id = $1 AND challenge_id = $2 FOR UPDATE`,
      [sellerId, challengeId]
    );
    const hadCorrect = previous.rows.some((attempt) => attempt.correct);
    const xpEarned = hadCorrect ? 0 : evaluation.correct ? (previous.rowCount ? 15 : 20) : previous.rowCount ? 0 : 5;
    await client.query(
      `INSERT INTO game_practice_attempts
         (seller_id, mode, challenge_id, choice_id, correct, score, competency, xp_earned)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
      [sellerId, challenge.mode, challengeId, choiceId, evaluation.correct, evaluation.score, evaluation.competency, xpEarned]
    );
    if (xpEarned) {
      await client.query(`UPDATE game_profiles SET total_xp = total_xp + $2 WHERE seller_id = $1`, [sellerId, xpEarned]);
    }
    const completed = await client.query<{ count: number }>(
      `SELECT COUNT(DISTINCT challenge_id)::int AS count
       FROM game_practice_attempts
       WHERE seller_id = $1 AND mode = $2 AND correct = true`,
      [sellerId, challenge.mode]
    );
    if (Number(completed.rows[0]?.count ?? 0) === practiceChallengeTotals[challenge.mode]) {
      const achievementId = challenge.mode === "duty" ? "duty-complete" : challenge.mode === "arena" ? "objection-decoder" : "solution-architect";
      await client.query(
        `INSERT INTO seller_game_achievements (seller_id, achievement_id)
         VALUES ($1, $2) ON CONFLICT (seller_id, achievement_id) DO NOTHING`,
        [sellerId, achievementId]
      );
    }
    await recordAnalytics(client, sellerId, "practice_answered", {
      mode: challenge.mode,
      challengeId,
      correct: evaluation.correct,
      competency: evaluation.competency,
    });
    return { ...evaluation, xpEarned };
  });
}

export async function updateGamePreferences(
  session: AcademySession,
  preferences: Partial<Pick<GameProfileSummary, "preferredMode" | "qualityPreference" | "leaderboardOptIn">>
) {
  const sellerId = await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) {
    const profile = memoryProfileFor(sellerId);
    if (preferences.preferredMode) profile.preferredMode = preferences.preferredMode;
    if (preferences.qualityPreference) profile.qualityPreference = preferences.qualityPreference;
    if (typeof preferences.leaderboardOptIn === "boolean") profile.leaderboardOptIn = preferences.leaderboardOptIn;
    return;
  }
  await transaction(async (client) => {
    await ensureGameProfile(sellerId, client);
    await client.query(
      `UPDATE game_profiles SET
         preferred_mode = COALESCE($2, preferred_mode),
         quality_preference = COALESCE($3, quality_preference),
         leaderboard_opt_in = COALESCE($4, leaderboard_opt_in)
       WHERE seller_id = $1`,
      [sellerId, preferences.preferredMode ?? null, preferences.qualityPreference ?? null, preferences.leaderboardOptIn ?? null]
    );
    await recordAnalytics(client, sellerId, "game_preferences_changed", preferences);
  });
}

export async function recordGameClientEvent(
  session: AcademySession,
  eventName: "scene_loaded" | "scene_load_failed" | "game_fallback_activated" | "accessibility_mode_changed" | "quality_mode_changed",
  metadata: Record<string, string | number | boolean> = {},
  sessionId?: string
) {
  const sellerId = await sellerIdForSession(session);
  if (!isAcademyDatabaseConfigured()) return;
  await query(
    `INSERT INTO game_analytics_events (seller_id, session_id, event_name, metadata)
     SELECT $1, $2::uuid, $3, $4::jsonb
     WHERE $2::uuid IS NULL
        OR EXISTS (
          SELECT 1 FROM game_sessions
          WHERE id = $2::uuid AND seller_id = $1
        )`,
    [sellerId, sessionId ?? null, eventName, JSON.stringify(metadata)]
  );
}

import "server-only";

import type { PoolClient } from "pg";
import { query, transaction, isAcademyDatabaseConfigured } from "@/lib/db/client";
import {
  productPrices,
  quizQuestions,
  simulationScenarios,
  trainingModules,
} from "@/lib/data/content";
import type { AcademySession, CentralUser } from "@/lib/auth/central-types";
import type {
  AdminStudentDetail,
  AcademyBootstrap,
  AdminAuditLog,
  CertificationStatus,
  ComplianceStatus,
  EvaluationReport,
  CrmRecord,
  Lead,
  LeaderboardEntry,
  LeadLevelId,
  ProductPrice,
  QuizQuestion,
  QuizLearningInsight,
  ScoreHistoryPoint,
  ScoreEvent,
  Seller,
  SellerRole,
  SimulationEvaluationSummary,
  SimulationScenario,
  SimulationSessionSummary,
  TrainingModule,
} from "@/lib/types";
import { evaluateQuiz, getLeadAccess, getLearningModuleForQuizBlock, isSellerApproved, resolveComplianceStatusAfterQuiz } from "@/lib/rules/scoring";

type SellerRow = {
  id: string;
  profile_id: string;
  central_user_id: string | null;
  name: string;
  email: string;
  role: SellerRole;
  score_total: string | number;
  current_level: number;
  compliance_status: ComplianceStatus;
  approved: boolean;
  approved_at: string | null;
  approved_by: string | null;
  approved_reason: string | null;
  daily_lead_limit: number;
  leads_assigned_today: number;
  conversion_rate: string | number;
  response_rate: string | number;
  simulations_passed: number;
  spin_simulation_passed: boolean;
  objection_simulation_passed: boolean;
  crm_completion_rate: string | number;
  compliance_violations: number;
  recurring_errors: string[];
  certified_at: string | null;
  blocked_until: string | null;
};

function toNumber(value: string | number | null | undefined) {
  return Number(value ?? 0);
}

function toSeller(row: SellerRow): Seller {
  return {
    id: row.id,
    profileId: row.profile_id,
    centralUserId: row.central_user_id ?? undefined,
    name: row.name,
    email: row.email,
    role: row.role,
    scoreTotal: Math.round(toNumber(row.score_total)),
    currentLevel: Math.min(Math.max(Number(row.current_level), 0), 5) as LeadLevelId,
    complianceStatus: row.compliance_status,
    approved: row.approved ?? false,
    approvedAt: row.approved_at ?? undefined,
    approvedBy: row.approved_by ?? undefined,
    approvedReason: row.approved_reason ?? undefined,
    dailyLeadLimit: row.daily_lead_limit,
    leadsAssignedToday: row.leads_assigned_today,
    responseRate: Math.round(toNumber(row.response_rate)),
    conversionRate: Math.round(toNumber(row.conversion_rate)),
    simulationsPassed: row.simulations_passed,
    spinSimulationPassed: row.spin_simulation_passed,
    objectionSimulationPassed: row.objection_simulation_passed,
    crmCompletionRate: Math.round(toNumber(row.crm_completion_rate)),
    complianceViolations: row.compliance_violations,
    certifiedAt: row.certified_at ?? undefined,
    blockedUntil: row.blocked_until ?? undefined,
    recurringErrors: Array.isArray(row.recurring_errors) ? row.recurring_errors : [],
  };
}

export function sellerFromSessionOnly(session: AcademySession): Seller {
  return {
    id: session.user.id,
    centralUserId: session.user.id,
    name: session.user.name,
    email: session.user.email,
    role: session.access.role,
    scoreTotal: 0,
    currentLevel: 0,
    complianceStatus: "safe",
    dailyLeadLimit: 0,
    leadsAssignedToday: 0,
    responseRate: 0,
    conversionRate: 0,
    approved: false,
    simulationsPassed: 0,
    spinSimulationPassed: false,
    objectionSimulationPassed: false,
    crmCompletionRate: 0,
    complianceViolations: 0,
    recurringErrors: [],
  };
}

async function seedCatalogWithClient(client: PoolClient) {
  for (const price of productPrices) {
    await client.query(
      `INSERT INTO product_prices (id, category, name, price, price_label, notes, min_lives)
       VALUES ($1, $2, $3, $4, $5, $6, $7)
       ON CONFLICT (id) DO UPDATE SET
         category = EXCLUDED.category,
         name = EXCLUDED.name,
         price = EXCLUDED.price,
         price_label = EXCLUDED.price_label,
         notes = EXCLUDED.notes,
         min_lives = EXCLUDED.min_lives`,
      [price.id, price.category, price.name, price.price, price.priceLabel, price.notes ?? null, price.minLives ?? null]
    );
  }

  for (const trainingModuleSeed of trainingModules) {
    const moduleResult = await client.query<{ id: string }>(
      `INSERT INTO training_modules
        (external_id, title, slug, description, objective, "order", is_eliminatory, required_score, cover_type, cards_json, exercise)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10::jsonb, $11)
       ON CONFLICT (external_id) DO UPDATE SET
        title = EXCLUDED.title,
        slug = EXCLUDED.slug,
        description = EXCLUDED.description,
        objective = EXCLUDED.objective,
        "order" = EXCLUDED."order",
        is_eliminatory = EXCLUDED.is_eliminatory,
        required_score = EXCLUDED.required_score,
        cover_type = EXCLUDED.cover_type,
        cards_json = EXCLUDED.cards_json,
        exercise = EXCLUDED.exercise
       RETURNING id`,
      [
        trainingModuleSeed.id,
        trainingModuleSeed.title,
        trainingModuleSeed.slug,
        trainingModuleSeed.description,
        trainingModuleSeed.objective,
        trainingModuleSeed.order,
        trainingModuleSeed.isEliminatory,
        trainingModuleSeed.requiredScore,
        trainingModuleSeed.coverType,
        JSON.stringify(trainingModuleSeed.cards),
        trainingModuleSeed.exercise,
      ]
    );

    const moduleId = moduleResult.rows[0].id;
    for (const [index, lesson] of trainingModuleSeed.lessons.entries()) {
      await client.query(
        `INSERT INTO lessons (external_id, module_id, title, content, video_embed_url, "order", duration_minutes)
         VALUES ($1, $2, $3, $4, $5, $6, $7)
         ON CONFLICT (module_id, external_id) DO UPDATE SET
          title = EXCLUDED.title,
          content = EXCLUDED.content,
          video_embed_url = EXCLUDED.video_embed_url,
          "order" = EXCLUDED."order",
          duration_minutes = EXCLUDED.duration_minutes`,
        [lesson.id, moduleId, lesson.title, lesson.content, lesson.videoEmbedUrl ?? null, index + 1, lesson.durationMinutes]
      );
    }
  }

  const quiz = await client.query<{ id: string }>(
    `INSERT INTO quizzes (external_id, title, type)
     VALUES ('diagnostic-inicial', 'Teste seus conhecimentos e melhore seu score', 'progression')
     ON CONFLICT (external_id) DO UPDATE SET title = EXCLUDED.title, type = EXCLUDED.type
     RETURNING id`
  );
  for (const question of quizQuestions) {
    await client.query(
      `INSERT INTO quiz_questions (quiz_id, external_id, question, options_json, correct_answer, explanation, category, weight)
       VALUES ($1, $2, $3, $4::jsonb, $5, $6, $7, $8)
       ON CONFLICT (quiz_id, external_id) DO UPDATE SET
        question = EXCLUDED.question,
        options_json = EXCLUDED.options_json,
        correct_answer = EXCLUDED.correct_answer,
        explanation = EXCLUDED.explanation,
        category = EXCLUDED.category,
        weight = EXCLUDED.weight`,
      [quiz.rows[0].id, question.id, question.question, JSON.stringify(question.options), question.correctAnswer, question.explanation, question.block, question.weight]
    );
  }

  for (const scenario of simulationScenarios) {
    await client.query(
      `INSERT INTO simulations
        (external_id, title, persona, context, pain, objections_json, transactional_state, difficulty, target_skills_json, opening_message)
       VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, $8, $9::jsonb, $10)
       ON CONFLICT (external_id) DO UPDATE SET
        title = EXCLUDED.title,
        persona = EXCLUDED.persona,
        context = EXCLUDED.context,
        pain = EXCLUDED.pain,
        objections_json = EXCLUDED.objections_json,
        transactional_state = EXCLUDED.transactional_state,
        difficulty = EXCLUDED.difficulty,
        target_skills_json = EXCLUDED.target_skills_json,
        opening_message = EXCLUDED.opening_message`,
      [
        scenario.id,
        scenario.title,
        scenario.persona,
        scenario.context,
        scenario.pain,
        JSON.stringify(scenario.objections),
        scenario.transactionalState,
        scenario.difficulty,
        JSON.stringify(scenario.targetSkills),
        scenario.openingMessage,
      ]
    );
  }
}

export async function ensureCatalogSeeded() {
  if (!isAcademyDatabaseConfigured()) return;
  await transaction(seedCatalogWithClient);
}

export async function syncCentralUserToAcademy(user: CentralUser, role: SellerRole) {
  if (!isAcademyDatabaseConfigured()) return null;
  return transaction(async (client) => {
    const profile = await client.query<{ id: string }>(
      `INSERT INTO profiles (central_user_id, name, email, role, central_status, last_synced_at)
       VALUES ($1, $2, $3, $4, $5, now())
       ON CONFLICT (central_user_id) DO UPDATE SET
        name = EXCLUDED.name,
        email = EXCLUDED.email,
        role = EXCLUDED.role,
        central_status = EXCLUDED.central_status,
        last_synced_at = now()
       RETURNING id`,
      [user.id, user.name, user.email, role, user.status]
    );

    const seller = await client.query<{ id: string }>(
      `INSERT INTO sellers (profile_id)
       VALUES ($1)
       ON CONFLICT (profile_id) DO NOTHING
       RETURNING id`,
      [profile.rows[0].id]
    );

    if (!seller.rows[0]) {
      const existing = await client.query<{ id: string }>("SELECT id FROM sellers WHERE profile_id = $1", [profile.rows[0].id]);
      return existing.rows[0]?.id ?? null;
    }

    await createInitialModuleProgress(client, seller.rows[0].id);
    return seller.rows[0].id;
  });
}

// Idempotente: o seller nasce em academy.eva_ensure_profile (sem progresso); aqui entra o 1o modulo.
async function ensureInitialModuleProgress(sellerId: string) {
  await query(
    `INSERT INTO seller_module_progress (seller_id, module_id, status, progress)
     SELECT $1, id, CASE WHEN "order" = 1 THEN 'in_progress' ELSE 'locked' END, 0 FROM training_modules
     ON CONFLICT (seller_id, module_id) DO NOTHING`,
    [sellerId]
  );
}

async function createInitialModuleProgress(client: PoolClient, sellerId: string) {
  const modules = await client.query<{ id: string; order: number }>('SELECT id, "order" FROM training_modules ORDER BY "order"');
  for (const moduleRow of modules.rows) {
    await client.query(
      `INSERT INTO seller_module_progress (seller_id, module_id, status, progress)
       VALUES ($1, $2, $3, 0)
       ON CONFLICT (seller_id, module_id) DO NOTHING`,
      [sellerId, moduleRow.id, moduleRow.order === 1 ? "in_progress" : "locked"]
    );
  }
}

export async function getSellerByUserId(userId: string) {
  if (!isAcademyDatabaseConfigured()) return null;
  const result = await query<SellerRow>(
    `SELECT s.*, p.central_user_id, p.name, p.email, p.role
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     WHERE p.user_id::text = $1
     LIMIT 1`,
    [userId]
  );
  return result.rows[0] ? toSeller(result.rows[0]) : null;
}

// Sessoes e2e (so fora de producao) nao tem profile na EVA: seguem pelo sync legado.
function isE2eSession(session: AcademySession) {
  return process.env.NODE_ENV !== "production" && session.user.id.startsWith("e2e-");
}

async function getSellerByCentralUserId(centralUserId: string) {
  if (!isAcademyDatabaseConfigured()) return null;
  const result = await query<SellerRow>(
    `SELECT s.*, p.central_user_id, p.name, p.email, p.role
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     WHERE p.central_user_id = $1
     LIMIT 1`,
    [centralUserId]
  );
  return result.rows[0] ? toSeller(result.rows[0]) : null;
}

/** Seller da sessao: pela EVA, profiles.user_id = sub (criado por academy.eva_ensure_profile). */
export async function getSellerForSession(session: AcademySession) {
  if (isE2eSession(session)) {
    await syncCentralUserToAcademy(session.user, session.access.role);
    return getSellerByCentralUserId(session.user.id);
  }
  return getSellerByUserId(session.user.id);
}

export async function getSellerById(sellerId: string) {
  if (!isAcademyDatabaseConfigured()) return null;
  const result = await query<SellerRow>(
    `SELECT s.*, p.central_user_id, p.name, p.email, p.role
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     WHERE s.id = $1
     LIMIT 1`,
    [sellerId]
  );
  return result.rows[0] ? toSeller(result.rows[0]) : null;
}

export async function getAdminStudentDetail(sellerId: string): Promise<AdminStudentDetail | null> {
  if (!isAcademyDatabaseConfigured()) return null;
  const seller = await getSellerById(sellerId);
  if (!seller) return null;

  const [modulesResult, quizAttemptsResult, simulationResult, conversationResult, scoreEvents] = await Promise.all([
    query<{
      external_id: string;
      title: string;
      status: TrainingModule["status"] | null;
      progress: number | null;
      completed_at: string | null;
      lessons_json: Array<{ id: string; title: string; durationMinutes: number; watchedAt: string | null }>;
    }>(
      `WITH lesson_details AS (
         SELECT tm.id AS module_id,
           jsonb_agg(jsonb_build_object(
             'id', lesson.external_id,
             'title', lesson.title,
             'durationMinutes', lesson.duration_minutes,
             'watchedAt', progress.watched_at
           ) ORDER BY lesson."order") AS lessons_json
         FROM training_modules tm
         JOIN lessons lesson ON lesson.module_id = tm.id
         LEFT JOIN seller_lesson_progress progress
           ON progress.lesson_id = lesson.id AND progress.seller_id = $1
         GROUP BY tm.id
       )
       SELECT tm.external_id,
         tm.title,
         COALESCE(module_progress.status, CASE WHEN tm."order" = 1 THEN 'in_progress' ELSE 'locked' END) AS status,
         COALESCE(module_progress.progress, 0)::int AS progress,
         module_progress.completed_at,
         COALESCE(lesson_details.lessons_json, '[]'::jsonb) AS lessons_json
       FROM training_modules tm
       LEFT JOIN seller_module_progress module_progress
         ON module_progress.module_id = tm.id AND module_progress.seller_id = $1
       LEFT JOIN lesson_details ON lesson_details.module_id = tm.id
       ORDER BY tm."order"`,
      [seller.id]
    ),
    query<{ id: string; score: number; passed: boolean; compliance_failed: boolean; created_at: string }>(
      `SELECT qa.id, qa.score, qa.passed, qa.compliance_failed, qa.created_at
       FROM quiz_attempts qa
       WHERE qa.seller_id = $1
       ORDER BY qa.created_at DESC
       LIMIT 20`,
      [seller.id]
    ),
    query<{
      id: string;
      external_id: string;
      title: string;
      status: string;
      started_at: string;
      finished_at: string | null;
      transcript_json: unknown;
      evaluation_id: string | null;
      score_total: number | null;
      approved: boolean | null;
      level_detected: string | null;
      scores_json: unknown;
      strengths_json: unknown;
      improvements_json: unknown;
      compliance_violations_json: unknown;
      next_action: string | null;
      raw_ai_json: unknown;
    }>(
      `SELECT ss.id,
         simulation.external_id,
         simulation.title,
         ss.status,
         ss.started_at,
         ss.finished_at,
         ss.transcript_json,
         evaluation.id AS evaluation_id,
         evaluation.score_total,
         evaluation.approved,
         evaluation.level_detected,
         evaluation.scores_json,
         evaluation.strengths_json,
         evaluation.improvements_json,
         evaluation.compliance_violations_json,
         evaluation.next_action,
         evaluation.raw_ai_json
       FROM simulation_sessions ss
       JOIN simulations simulation ON simulation.id = ss.simulation_id
       LEFT JOIN simulation_evaluations evaluation ON evaluation.session_id = ss.id
       WHERE ss.seller_id = $1
       ORDER BY ss.started_at DESC
       LIMIT 50`,
      [seller.id]
    ),
    query<{ id: string; score_total: number; conversation_text: string; analysis_json: unknown; created_at: string }>(
      `SELECT id, score_total, conversation_text, analysis_json, created_at
       FROM conversation_reviews
       WHERE seller_id = $1
       ORDER BY created_at DESC
       LIMIT 30`,
      [seller.id]
    ),
    scoreEventsForSeller(seller.id),
  ]);

  return {
    seller,
    modules: modulesResult.rows.map((row) => ({
      id: row.external_id,
      title: row.title,
      status: row.status ?? "locked",
      progress: Number(row.progress ?? 0),
      completedAt: row.completed_at ?? undefined,
      lessons: (Array.isArray(row.lessons_json) ? row.lessons_json : []).map((lesson) => ({
        id: lesson.id,
        title: lesson.title,
        durationMinutes: Number(lesson.durationMinutes ?? 0),
        watchedAt: lesson.watchedAt ?? undefined,
      })),
    })),
    quizAttempts: quizAttemptsResult.rows.map((row) => ({
      id: row.id,
      score: Number(row.score),
      passed: row.passed,
      complianceFailed: row.compliance_failed,
      createdAt: row.created_at,
    })),
    simulations: simulationResult.rows.map((row) => ({
      id: row.id,
      simulationId: row.external_id,
      simulationTitle: row.title,
      status: row.status === "finished" ? "finished" : row.status === "started" ? "started" : "in_progress",
      startedAt: row.started_at,
      finishedAt: row.finished_at ?? undefined,
      messages: safeTranscriptArray(row.transcript_json)
        .map((message, index) => ({
          id: message.id ?? `message-${index}`,
          role: message.role,
          text: getTextFromStoredMessage(message),
        }))
        .filter((message) => Boolean(message.text)),
      report: row.evaluation_id && row.score_total != null && row.approved != null && row.level_detected && row.next_action
        ? normalizeReport({
          score_total: row.score_total,
          approved: row.approved,
          level_detected: row.level_detected,
          scores_json: row.scores_json,
          strengths_json: row.strengths_json,
          improvements_json: row.improvements_json,
          compliance_violations_json: row.compliance_violations_json,
          next_action: row.next_action,
          raw_ai_json: row.raw_ai_json,
        })
        : undefined,
    })),
    conversations: conversationResult.rows.map((row) => {
      const rawReport = row.analysis_json as Partial<EvaluationReport> | null;
      return {
        id: row.id,
        scoreTotal: Number(row.score_total),
        conversationText: row.conversation_text,
        report: rawReport && typeof rawReport.score_total === "number" ? rawReport as EvaluationReport : undefined,
        createdAt: row.created_at,
      };
    }),
    scoreEvents,
  };
}

async function listProductPrices(): Promise<ProductPrice[]> {
  const result = await query<{
    id: string;
    category: ProductPrice["category"];
    name: string;
    price: string;
    price_label: string;
    notes: string | null;
    min_lives: number | null;
  }>("SELECT * FROM product_prices ORDER BY category, min_lives NULLS FIRST, price");
  return result.rows.map((row) => ({
    id: row.id,
    category: row.category,
    name: row.name,
    price: Number(row.price),
    priceLabel: row.price_label,
    notes: row.notes ?? undefined,
    minLives: row.min_lives ?? undefined,
  }));
}

async function listTrainingModules(sellerId: string): Promise<TrainingModule[]> {
  const result = await query<{
    id: string;
    external_id: string;
    title: string;
    slug: string;
    description: string;
    objective: string;
    order: number;
    is_eliminatory: boolean;
    required_score: number;
    cover_type: string;
    cards_json: string[];
    exercise: string;
    status: TrainingModule["status"] | null;
    progress: number | null;
    lessons_json: Array<{ id: string; title: string; content: string; durationMinutes: number; videoEmbedUrl?: string }>;
  }>(
    `WITH lesson_agg AS (
       SELECT module_id,
        jsonb_agg(jsonb_build_object(
          'id', external_id,
          'title', title,
          'content', content,
          'durationMinutes', duration_minutes,
          'videoEmbedUrl', video_embed_url
        ) ORDER BY "order") AS lessons_json
       FROM lessons
       GROUP BY module_id
     )
     SELECT m.*, p.status, p.progress, COALESCE(l.lessonS_json, '[]'::jsonb) AS lessons_json
     FROM training_modules m
     LEFT JOIN seller_module_progress p ON p.module_id = m.id AND p.seller_id = $1
     LEFT JOIN lesson_agg l ON l.module_id = m.id
     ORDER BY m."order"`,
    [sellerId]
  );

  return result.rows.map((row) => ({
    id: row.external_id,
    order: row.order,
    title: row.title,
    slug: row.slug,
    description: row.description,
    objective: row.objective,
    isEliminatory: row.is_eliminatory,
    requiredScore: row.required_score,
    coverType: row.cover_type,
    status: row.status ?? (row.order === 1 ? "in_progress" : "locked"),
    progress: row.progress ?? 0,
    lessons: row.lessons_json.map((lesson) => ({
      id: lesson.id,
      title: lesson.title,
      content: lesson.content,
      durationMinutes: lesson.durationMinutes,
      videoEmbedUrl: lesson.videoEmbedUrl,
    })),
    cards: Array.isArray(row.cards_json) ? row.cards_json : [],
    exercise: row.exercise,
    flashcards: [],
  }));
}

async function listQuizQuestions(): Promise<QuizQuestion[]> {
  const result = await query<{
    external_id: string;
    category: QuizQuestion["block"];
    question: string;
    options_json: string[];
    correct_answer: string;
    explanation: string;
    weight: number;
  }>(
    `SELECT qq.*
     FROM quiz_questions qq
     JOIN quizzes q ON q.id = qq.quiz_id
     WHERE q.external_id = 'diagnostic-inicial'
     ORDER BY qq.created_at, qq.external_id`
  );
  return result.rows.map((row) => ({
    id: row.external_id,
    block: row.category,
    question: row.question,
    options: Array.isArray(row.options_json) ? row.options_json : [],
    correctAnswer: row.correct_answer,
    explanation: row.explanation,
    weight: row.weight,
  }));
}

async function listSimulations(): Promise<SimulationScenario[]> {
  const result = await query<{
    external_id: string;
    title: string;
    persona: string;
    context: string;
    pain: string;
    objections_json: string[];
    transactional_state: string;
    difficulty: SimulationScenario["difficulty"];
    target_skills_json: string[];
    opening_message: string;
  }>("SELECT * FROM simulations ORDER BY created_at, external_id");
  return result.rows.map((row) => ({
    id: row.external_id,
    title: row.title,
    persona: row.persona,
    context: row.context,
    pain: row.pain,
    objections: Array.isArray(row.objections_json) ? row.objections_json : [],
    transactionalState: row.transactional_state,
    difficulty: row.difficulty,
    targetSkills: Array.isArray(row.target_skills_json) ? row.target_skills_json : [],
    openingMessage: row.opening_message,
  }));
}

async function listLeads(seller: Seller): Promise<Lead[]> {
  const isAdmin = seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin";
  const result = await query<{
    id: string;
    name: string;
    company: string | null;
    type: Lead["type"];
    lives_count: number;
    pain: string;
    source: string;
    product_interest: string;
    lead_score: number;
    urgency: Lead["urgency"];
    is_decision_maker: boolean;
    status: Lead["status"];
    assigned_name: string | null;
    next_step: string;
  }>(
    `SELECT l.*, p.name AS assigned_name
     FROM leads l
     LEFT JOIN sellers s ON s.id = l.assigned_to
     LEFT JOIN profiles p ON p.id = s.profile_id
     WHERE ($2::boolean = true OR l.assigned_to = $1)
     ORDER BY l.created_at DESC
     LIMIT 100`,
    [seller.id, isAdmin]
  );
  return result.rows.map((row) => ({
    id: row.id,
    name: row.name,
    company: row.company ?? "",
    type: row.type,
    livesCount: row.lives_count,
    pain: row.pain,
    source: row.source,
    productInterest: row.product_interest,
    leadScore: row.lead_score,
    urgency: row.urgency,
    isDecisionMaker: row.is_decision_maker,
    status: row.status,
    assignedTo: row.assigned_name ?? undefined,
    nextStep: row.next_step,
  }));
}

async function listSellers(): Promise<Seller[]> {
  const result = await query<SellerRow>(
    `SELECT s.*, p.central_user_id, p.name, p.email, p.role
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     ORDER BY s.score_total DESC, p.name`
  );
  return result.rows.map(toSeller);
}

function toLeaderboardDisplayName(name: string) {
  const parts = name.trim().split(/\s+/).filter(Boolean);
  if (parts.length <= 1) return parts[0] ?? "Aluno";
  return `${parts[0]} ${parts.at(-1)?.charAt(0) ?? ""}.`;
}

async function listLeaderboard(): Promise<LeaderboardEntry[]> {
  const result = await query<{ name: string; score_total: string | number; current_level: number }>(
    `SELECT p.name, s.score_total, s.current_level
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     WHERE p.role = 'seller'
       AND s.score_total > 0
       AND s.compliance_status = 'safe'
       AND (s.blocked_until IS NULL OR s.blocked_until <= now())
     ORDER BY s.score_total DESC, p.name
     LIMIT 3`
  );

  return result.rows.map((row) => ({
    displayName: toLeaderboardDisplayName(row.name),
    scoreTotal: Math.round(toNumber(row.score_total)),
    currentLevel: Math.min(Math.max(Number(row.current_level), 0), 5) as LeadLevelId,
  }));
}

export async function listApprovedActiveSellersForEva() {
  const result = await query<{
    id: string;
    name: string;
    email: string;
    score_total: number;
    current_level: number;
    daily_lead_limit: number;
    approved_at: string | null;
  }>(
    `SELECT s.id, p.name, p.email, s.score_total, s.current_level, s.daily_lead_limit, s.approved_at
     FROM sellers s
     JOIN profiles p ON p.id = s.profile_id
     WHERE s.approved = true
       AND (s.blocked_until IS NULL OR s.blocked_until <= now())
     ORDER BY p.name`
  );

  return result.rows.map((row) => ({
    id: row.id,
    name: row.name,
    email: row.email,
    scoreTotal: Math.round(Number(row.score_total)),
    currentLevel: Math.min(Math.max(Number(row.current_level), 0), 5) as LeadLevelId,
    dailyLeadLimit: row.daily_lead_limit,
    approvedAt: row.approved_at ?? undefined,
  }));
}

async function scoreHistoryForSeller(sellerId: string): Promise<ScoreHistoryPoint[]> {
  const result = await query<ScoreHistoryPoint>(
    `WITH weeks AS (
       SELECT date_trunc('week', created_at)::date AS week_start,
        max(score_after)::int AS score,
        count(*) FILTER (WHERE source_type = 'simulation')::int AS simulations
       FROM seller_score_events
       WHERE seller_id = $1
       GROUP BY 1
     ),
     compliance AS (
       SELECT date_trunc('week', created_at)::date AS week_start, count(*)::int AS compliance
       FROM compliance_events
       WHERE seller_id = $1
       GROUP BY 1
     ),
     conversions AS (
       SELECT date_trunc('week', updated_at)::date AS week_start, count(*)::int AS conversions
       FROM leads
       WHERE assigned_to = $1 AND status = 'ganho'
       GROUP BY 1
     )
     SELECT
       'Sem ' || row_number() OVER (ORDER BY w.week_start)::text AS week,
       w.score,
       w.simulations,
       COALESCE(c.compliance, 0)::int AS compliance,
       COALESCE(v.conversions, 0)::int AS conversions
     FROM weeks w
     LEFT JOIN compliance c ON c.week_start = w.week_start
     LEFT JOIN conversions v ON v.week_start = w.week_start
     ORDER BY w.week_start`,
    [sellerId]
  );
  return result.rows;
}

async function scoreEventsForSeller(sellerId: string): Promise<ScoreEvent[]> {
  const result = await query<{
    id: string;
    source_type: string;
    delta: number;
    score_after: number;
    reason: string;
    created_at: string;
  }>(
    `SELECT id, source_type, delta, score_after, reason, created_at
     FROM seller_score_events
     WHERE seller_id = $1
     ORDER BY created_at DESC
     LIMIT 12`,
    [sellerId]
  );

  return result.rows.map((row) => ({
    id: row.id,
    sourceType: row.source_type,
    delta: Number(row.delta),
    scoreAfter: Number(row.score_after),
    reason: row.reason,
    createdAt: row.created_at,
  }));
}

async function quizLearningForSeller(sellerId: string): Promise<QuizLearningInsight> {
  const latestAttempt = await query<{ score: number; created_at: string }>(
    `SELECT qa.score, qa.created_at
     FROM quiz_attempts qa
     JOIN quizzes q ON q.id = qa.quiz_id
     WHERE qa.seller_id = $1 AND q.external_id = 'diagnostic-inicial'
     ORDER BY qa.created_at DESC
     LIMIT 1`,
    [sellerId]
  );
  const attemptCount = await query<{ count: number }>(
    `SELECT count(*)::int AS count
     FROM quiz_attempts qa
     JOIN quizzes q ON q.id = qa.quiz_id
     WHERE qa.seller_id = $1 AND q.external_id = 'diagnostic-inicial'`,
    [sellerId]
  );

  if (!latestAttempt.rows[0]) {
    return { attemptCount: 0, errors: [], recommendedModules: [] };
  }

  const errors = await query<{
    question_id: string;
    block: QuizQuestion["block"];
    question: string;
    selected_answer: string | null;
    correct_answer: string;
    explanation: string;
  }>(
    `WITH latest AS (
       SELECT qa.answers_json
       FROM quiz_attempts qa
       JOIN quizzes q ON q.id = qa.quiz_id
       WHERE qa.seller_id = $1 AND q.external_id = 'diagnostic-inicial'
       ORDER BY qa.created_at DESC
       LIMIT 1
     )
     SELECT qq.external_id AS question_id,
       qq.category AS block,
       qq.question,
       latest.answers_json ->> qq.external_id AS selected_answer,
       qq.correct_answer,
       qq.explanation
     FROM latest
     CROSS JOIN quiz_questions qq
     JOIN quizzes q ON q.id = qq.quiz_id
     WHERE q.external_id = 'diagnostic-inicial'
       AND latest.answers_json ->> qq.external_id IS DISTINCT FROM qq.correct_answer
     ORDER BY qq.created_at, qq.external_id`,
    [sellerId]
  );

  const insightErrors = errors.rows.map((row) => {
    const learningModule = getLearningModuleForQuizBlock(row.block);
    return {
      questionId: row.question_id,
      block: row.block,
      question: row.question,
      selectedAnswer: row.selected_answer ?? undefined,
      correctAnswer: row.correct_answer,
      explanation: row.explanation,
      moduleSlug: learningModule?.slug,
      moduleTitle: learningModule?.title,
    };
  });

  const grouped = new Map<string, { title: string; errorCount: number }>();
  for (const error of insightErrors) {
    if (!error.moduleSlug || !error.moduleTitle) continue;
    const current = grouped.get(error.moduleSlug) ?? { title: error.moduleTitle, errorCount: 0 };
    current.errorCount += 1;
    grouped.set(error.moduleSlug, current);
  }

  return {
    attemptCount: Number(attemptCount.rows[0]?.count ?? 0),
    latestScore: Number(latestAttempt.rows[0].score),
    latestAttemptAt: latestAttempt.rows[0].created_at,
    errors: insightErrors,
    recommendedModules: [...grouped.entries()]
      .sort(([, first], [, second]) => second.errorCount - first.errorCount)
      .map(([slug, value]) => ({
        slug,
        title: value.title,
        errorCount: value.errorCount,
        reason: `Revise ${value.title}: ${value.errorCount} questão(ões) precisam de reforço.`,
      })),
  };
}

function clampPercent(value: number) {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(100, Math.round(value)));
}

function normalizeReport(row: {
  score_total: number;
  approved: boolean;
  level_detected: string;
  scores_json: unknown;
  strengths_json: unknown;
  improvements_json: unknown;
  compliance_violations_json: unknown;
  next_action: string;
  raw_ai_json: unknown;
}): EvaluationReport {
  const raw = row.raw_ai_json as Partial<EvaluationReport> | null;
  if (raw && typeof raw === "object" && typeof raw.score_total === "number" && raw.scores) {
    return raw as EvaluationReport;
  }

  return {
    score_total: row.score_total,
    aprovado: row.approved,
    nivel: row.level_detected,
    scores: row.scores_json as EvaluationReport["scores"],
    erros_graves: [],
    pontos_fortes: Array.isArray(row.strengths_json) ? row.strengths_json as string[] : [],
    pontos_a_melhorar: Array.isArray(row.improvements_json) ? row.improvements_json as string[] : [],
    feedback_para_o_vendedor: row.next_action,
    violacoes_compliance: Array.isArray(row.compliance_violations_json) ? row.compliance_violations_json as string[] : [],
    liberacao_de_leads: {
      status: row.approved ? "liberado" : "bloqueado",
      tipo_de_lead: row.level_detected,
      limite_diario: row.approved ? 10 : 0,
    },
    proxima_acao: row.next_action,
  };
}

async function listSimulationEvaluations(seller: Seller): Promise<SimulationEvaluationSummary[]> {
  const isAdmin = seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin";
  const result = await query<{
    id: string;
    seller_id: string;
    seller_name: string | null;
    simulation_external_id: string | null;
    simulation_title: string | null;
    score_total: number;
    approved: boolean;
    level_detected: string;
    scores_json: unknown;
    strengths_json: unknown;
    improvements_json: unknown;
    compliance_violations_json: unknown;
    next_action: string;
    raw_ai_json: unknown;
    created_at: string;
  }>(
    `SELECT
       e.*,
       p.name AS seller_name,
       sim.external_id AS simulation_external_id,
       sim.title AS simulation_title
     FROM simulation_evaluations e
     JOIN sellers seller ON seller.id = e.seller_id
     JOIN profiles p ON p.id = seller.profile_id
     LEFT JOIN simulation_sessions ss ON ss.id = e.session_id
     LEFT JOIN simulations sim ON sim.id = ss.simulation_id
     WHERE ($2::boolean = true OR e.seller_id = $1)
     ORDER BY e.created_at DESC
     LIMIT 100`,
    [seller.id, isAdmin]
  );

  return result.rows.map((row) => ({
    id: row.id,
    sellerId: row.seller_id,
    sellerName: row.seller_name ?? undefined,
    simulationId: row.simulation_external_id ?? undefined,
    simulationTitle: row.simulation_title ?? "Simulacao sem cenario vinculado",
    scoreTotal: row.score_total,
    approved: row.approved,
    levelDetected: row.level_detected,
    report: normalizeReport(row),
    createdAt: row.created_at,
  }));
}

async function listConversationReviews(seller: Seller): Promise<AcademyBootstrap["conversations"]> {
  const isAdmin = seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin";
  const result = await query<{
    id: string;
    seller_id: string;
    seller_name: string | null;
    lead_id: string | null;
    company: string | null;
    score_total: number;
    created_at: string;
  }>(
    `SELECT cr.id, cr.seller_id, p.name AS seller_name, cr.lead_id, l.company, cr.score_total, cr.created_at
     FROM conversation_reviews cr
     JOIN sellers s ON s.id = cr.seller_id
     JOIN profiles p ON p.id = s.profile_id
     LEFT JOIN leads l ON l.id = cr.lead_id
     WHERE ($2::boolean = true OR cr.seller_id = $1)
     ORDER BY cr.created_at DESC
     LIMIT 50`,
    [seller.id, isAdmin]
  );

  return result.rows.map((row) => ({
    id: row.id,
    sellerId: row.seller_id,
    sellerName: row.seller_name ?? undefined,
    leadId: row.lead_id ?? undefined,
    title: row.company ? `Revisao - ${row.company}` : "Revisao de conversa manual",
    scoreTotal: row.score_total,
    createdAt: row.created_at,
  }));
}

async function certificationForSeller(seller: Seller): Promise<CertificationStatus> {
  const quizResult = await query<{
    category: string;
    correct_weight: string;
    total_weight: string;
  }>(
    `WITH latest AS (
       SELECT answers_json
       FROM quiz_attempts
       WHERE seller_id = $1
       ORDER BY created_at DESC
       LIMIT 1
     )
     SELECT
       qq.category,
       COALESCE(sum(CASE WHEN latest.answers_json ->> qq.external_id = qq.correct_answer THEN qq.weight ELSE 0 END), 0)::numeric AS correct_weight,
       COALESCE(sum(qq.weight), 0)::numeric AS total_weight
     FROM latest
     CROSS JOIN quizzes q
     JOIN quiz_questions qq ON qq.quiz_id = q.id
     WHERE q.external_id = 'diagnostic-inicial'
     GROUP BY qq.category`,
    [seller.id]
  );
  const byCategory = new Map(
    quizResult.rows.map((row) => [
      row.category,
      Number(row.total_weight) > 0 ? (Number(row.correct_weight) / Number(row.total_weight)) * 100 : 0,
    ])
  );

  const simulation = await query<{ average_score: string }>(
    "SELECT COALESCE(avg(score_total), 0)::numeric(10,1) AS average_score FROM simulation_evaluations WHERE seller_id = $1 AND approved = true",
    [seller.id]
  );
  const productScore = clampPercent(byCategory.get("Produto") ?? 0);
  const priceScore = clampPercent(byCategory.get("Preços") ?? byCategory.get("Precos") ?? 0);
  const complianceScore = seller.complianceStatus === "failed" ? clampPercent(byCategory.get("Compliance") ?? 0) : 100;
  const simulationScore = clampPercent(Number(simulation.rows[0]?.average_score ?? 0));
  const crmScore = clampPercent(seller.crmCompletionRate);

  const requirements: CertificationStatus["requirements"] = [
    { key: "product", label: "Produto", score: productScore, minimum: 80, passed: productScore >= 80, source: "Ultimo quiz diagnostico" },
    { key: "price", label: "Preco", score: priceScore, minimum: 90, passed: priceScore >= 90, source: "Bloco de precos do quiz" },
    { key: "compliance", label: "Compliance", score: complianceScore, minimum: 100, passed: complianceScore >= 100, source: "Quiz + status de compliance" },
    { key: "simulation", label: "Simulacao", score: simulationScore, minimum: 80, passed: simulationScore >= 80, source: "Media de simulacoes aprovadas" },
    { key: "crm", label: "CRM", score: crmScore, minimum: 100, passed: crmScore >= 100, source: "Campos obrigatorios preenchidos" },
  ];

  return {
    ready: requirements.every((item) => item.passed),
    certifiedAt: seller.certifiedAt,
    requirements,
  };
}

async function listAdminAuditLogs(): Promise<AdminAuditLog[]> {
  const result = await query<{
    id: string;
    actor_central_user_id: string;
    actor_name: string | null;
    target_seller_id: string | null;
    target_name: string | null;
    action: string;
    reason: string;
    metadata: Record<string, unknown>;
    created_at: string;
  }>(
    `SELECT
       a.*,
       actor.name AS actor_name,
       target_profile.name AS target_name
     FROM admin_audit_logs a
     LEFT JOIN profiles actor ON actor.central_user_id = a.actor_central_user_id
     LEFT JOIN sellers target_seller ON target_seller.id = a.target_seller_id
     LEFT JOIN profiles target_profile ON target_profile.id = target_seller.profile_id
     ORDER BY a.created_at DESC
     LIMIT 30`
  );

  return result.rows.map((row) => ({
    id: row.id,
    actorCentralUserId: row.actor_central_user_id,
    actorName: row.actor_name ?? undefined,
    targetSellerId: row.target_seller_id ?? undefined,
    targetSellerName: row.target_name ?? undefined,
    action: row.action,
    reason: row.reason,
    metadata: row.metadata ?? {},
    createdAt: row.created_at,
  }));
}

async function adminOverview() {
  const result = await query<{
    active_sellers: number;
    average_score: string;
    compliance_events: number;
    certified_sellers: number;
    approved_sellers: number;
    blocked_sellers: number;
    average_conversion_rate: string;
    average_response_rate: string;
  }>(
    `SELECT
      count(*)::int AS active_sellers,
      COALESCE(avg(score_total), 0)::numeric(10,1) AS average_score,
      (SELECT count(*)::int FROM compliance_events WHERE resolved = false) AS compliance_events,
      count(*) FILTER (WHERE certified_at IS NOT NULL)::int AS certified_sellers,
      count(*) FILTER (WHERE approved = true)::int AS approved_sellers,
      count(*) FILTER (WHERE blocked_until IS NOT NULL AND blocked_until > now())::int AS blocked_sellers,
      COALESCE(avg(conversion_rate), 0)::numeric(10,1) AS average_conversion_rate,
      COALESCE(avg(response_rate), 0)::numeric(10,1) AS average_response_rate
     FROM sellers`
  );
  const row = result.rows[0];
  return {
    activeSellers: row?.active_sellers ?? 0,
    averageScore: Number(row?.average_score ?? 0),
    complianceEvents: row?.compliance_events ?? 0,
    certifiedSellers: row?.certified_sellers ?? 0,
    approvedSellers: row?.approved_sellers ?? 0,
    blockedSellers: row?.blocked_sellers ?? 0,
    averageConversionRate: Number(row?.average_conversion_rate ?? 0),
    averageResponseRate: Number(row?.average_response_rate ?? 0),
  };
}

export async function getAcademyBootstrap(session: AcademySession): Promise<AcademyBootstrap> {
  if (!isAcademyDatabaseConfigured()) {
    const seller = sellerFromSessionOnly(session);
    const useCatalogFixture = process.env.NODE_ENV !== "production" && process.env.ACADEMY_E2E_SESSION === "true";
    return {
      seller,
      sellers: [seller],
      trainingModules: useCatalogFixture ? trainingModules : [],
      productPrices: useCatalogFixture ? productPrices : [],
      quizQuestions: useCatalogFixture ? quizQuestions : [],
      simulationScenarios: useCatalogFixture ? simulationScenarios : [],
      leads: [],
      scoreHistory: [],
      scoreEvents: [],
      leaderboard: [],
      quizLearning: { attemptCount: 0, errors: [], recommendedModules: [] },
      conversations: [],
      simulationEvaluations: [],
      certification: { ready: false, requirements: [] },
      adminAuditLogs: [],
      adminOverview: {
        activeSellers: 1,
        averageScore: 0,
        complianceEvents: 0,
        certifiedSellers: 0,
        approvedSellers: 0,
        blockedSellers: 0,
        averageConversionRate: 0,
        averageResponseRate: 0,
      },
    };
  }

  await ensureCatalogSeeded();
  const sessionSeller = await getSellerForSession(session);
  const seller = sessionSeller ?? sellerFromSessionOnly(session);
  if (sessionSeller) await ensureInitialModuleProgress(sessionSeller.id);
  const [sellers, modules, prices, questions, simulations, leads, history, scoreEvents, leaderboard, quizLearning, conversations, evaluations, certification, auditLogs, overview] = await Promise.all([
    seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin" ? listSellers() : Promise.resolve([seller]),
    listTrainingModules(seller.id),
    listProductPrices(),
    listQuizQuestions(),
    listSimulations(),
    listLeads(seller),
    scoreHistoryForSeller(seller.id),
    scoreEventsForSeller(seller.id),
    listLeaderboard(),
    quizLearningForSeller(seller.id),
    listConversationReviews(seller),
    listSimulationEvaluations(seller),
    certificationForSeller(seller),
    seller.role === "root_admin" ? listAdminAuditLogs() : Promise.resolve([]),
    adminOverview(),
  ]);

  return {
    seller,
    sellers,
    trainingModules: modules,
    productPrices: prices,
    quizQuestions: questions,
    simulationScenarios: simulations,
    leads,
    scoreHistory: history,
    scoreEvents,
    leaderboard,
    quizLearning,
    conversations,
    simulationEvaluations: evaluations,
    certification,
    adminAuditLogs: auditLogs,
    adminOverview: overview,
  };
}

async function persistSellerApproval(
  client: PoolClient,
  sellerId: string,
  sellerSnapshot: Seller,
  reason: string
) {
  const approved = isSellerApproved(sellerSnapshot);
  await client.query(
    `UPDATE sellers
     SET approved = $2,
      approved_at = CASE WHEN $2 THEN COALESCE(approved_at, now()) ELSE NULL END,
      approved_reason = $3
     WHERE id = $1`,
    [sellerId, approved, reason]
  );
}

export async function saveQuizAttemptForSession(session: AcademySession, answers: Record<string, string>) {
  await ensureCatalogSeeded();
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  const questions = await listQuizQuestions();
  const result = evaluateQuiz(answers, questions);
  const quiz = await query<{ id: string }>("SELECT id FROM quizzes WHERE external_id = 'diagnostic-inicial' LIMIT 1");
  if (!quiz.rows[0]) throw new Error("Quiz diagnostico nao encontrado.");

  await transaction(async (client) => {
    await client.query(
      `INSERT INTO quiz_attempts (seller_id, quiz_id, score, answers_json, passed, compliance_failed)
       VALUES ($1, $2, $3, $4::jsonb, $5, $6)`,
      [seller.id, quiz.rows[0].id, result.percentage, JSON.stringify(answers), result.passed, result.complianceFailed]
    );

    const newScore = result.complianceFailed ? Math.min(result.percentage, 69) : Math.max(seller.scoreTotal, result.percentage);
    const updatedCompliance = resolveComplianceStatusAfterQuiz(result);
    const access = getLeadAccess({ ...seller, scoreTotal: newScore, complianceStatus: updatedCompliance });
    const nextLeadLimit = typeof access.dailyLimit === "number" ? access.dailyLimit : 99;
    const nextSeller: Seller = {
      ...seller,
      scoreTotal: newScore,
      currentLevel: access.level.id,
      complianceStatus: updatedCompliance,
      dailyLeadLimit: nextLeadLimit,
    };

    await client.query(
      `UPDATE sellers
       SET score_total = $2,
        current_level = $3,
        compliance_status = $4,
        daily_lead_limit = $5
       WHERE id = $1`,
      [seller.id, nextSeller.scoreTotal, nextSeller.currentLevel, nextSeller.complianceStatus, nextSeller.dailyLeadLimit]
    );
    await persistSellerApproval(client, seller.id, nextSeller, "Recalculo automatico pela prova diagnostica concluida.");
    await client.query(
      `INSERT INTO seller_score_events (seller_id, source_type, delta, score_after, reason)
       VALUES ($1, 'quiz', $2, $3, $4)`,
      [seller.id, newScore - seller.scoreTotal, newScore, result.complianceFailed ? "Falha em compliance no quiz" : "Quiz diagnostico concluido"]
    );
  });

  return result;
}

export async function saveConversationReviewForSession(session: AcademySession, conversationText: string, report: EvaluationReport) {
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  const saved = await query<{ id: string }>(
    `INSERT INTO conversation_reviews (seller_id, conversation_text, score_total, analysis_json)
     VALUES ($1, $2, $3, $4::jsonb)
     RETURNING id`,
    [seller.id, conversationText, report.score_total, JSON.stringify(report)]
  );
  return saved.rows[0]?.id ?? null;
}

export async function saveSimulationEvaluationForSession(
  session: AcademySession,
  simulationExternalId: string,
  transcript: string,
  report: EvaluationReport
) {
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  await transaction(async (client) => {
    const simulation = await client.query<{ id: string }>("SELECT id FROM simulations WHERE external_id = $1 LIMIT 1", [simulationExternalId]);
    const simulationId = simulation.rows[0]?.id;
    const sessionResult = simulationId
      ? await client.query<{ id: string }>(
          `INSERT INTO simulation_sessions (seller_id, simulation_id, status, transcript_json, finished_at)
           VALUES ($1, $2, 'finished', $3::jsonb, now())
           RETURNING id`,
          [seller.id, simulationId, JSON.stringify([{ role: "transcript", text: transcript }])]
        )
      : { rows: [] as Array<{ id: string }> };

    await client.query(
      `INSERT INTO simulation_evaluations
        (session_id, seller_id, score_total, scores_json, approved, level_detected, strengths_json, improvements_json, compliance_violations_json, next_action, raw_ai_json)
       VALUES ($1, $2, $3, $4::jsonb, $5, $6, $7::jsonb, $8::jsonb, $9::jsonb, $10, $11::jsonb)`,
      [
        sessionResult.rows[0]?.id ?? null,
        seller.id,
        report.score_total,
        JSON.stringify(report.scores),
        report.aprovado,
        report.nivel,
        JSON.stringify(report.pontos_fortes),
        JSON.stringify(report.pontos_a_melhorar),
        JSON.stringify(report.violacoes_compliance),
        report.proxima_acao,
        JSON.stringify(report),
      ]
    );

    const nextScore = Math.max(seller.scoreTotal, report.score_total);
    const recalculatedAccess = getLeadAccess({ ...seller, scoreTotal: nextScore });
    const nextDailyLimit = typeof recalculatedAccess.dailyLimit === "number" ? recalculatedAccess.dailyLimit : 99;
    const nextSimulationsPassed = seller.simulationsPassed + (report.aprovado ? 1 : 0);
    const nextSeller: Seller = {
      ...seller,
      scoreTotal: nextScore,
      currentLevel: recalculatedAccess.level.id,
      dailyLeadLimit: nextDailyLimit,
      simulationsPassed: nextSimulationsPassed,
      complianceViolations: seller.complianceViolations + report.violacoes_compliance.length,
    };

    await client.query(
      `UPDATE sellers
       SET score_total = GREATEST(score_total, $2),
        current_level = $5,
        daily_lead_limit = $6,
        simulations_passed = simulations_passed + CASE WHEN $3 THEN 1 ELSE 0 END,
        compliance_violations = compliance_violations + $4
       WHERE id = $1`,
      [
        seller.id,
        report.score_total,
        report.aprovado,
        report.violacoes_compliance.length,
        recalculatedAccess.level.id,
        nextDailyLimit,
      ]
    );
    await persistSellerApproval(client, seller.id, nextSeller, "Recalculo automatico por simulacao.");

    await client.query(
      `INSERT INTO seller_score_events (seller_id, source_type, source_id, delta, score_after, reason)
       VALUES ($1, 'simulation', $2, $3, $4, $5)`,
      [
        seller.id,
        sessionResult.rows[0]?.id ?? null,
        report.score_total - seller.scoreTotal,
        nextScore,
        report.aprovado ? "Simulacao aprovada" : "Simulacao finalizada com pontos de melhoria",
      ]
    );
  });
}

export async function saveSimulationEvaluationForStoredSession(
  session: AcademySession,
  simulationSessionId: string,
  report: EvaluationReport
) {
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);

  await transaction(async (client) => {
    const storedSession = await client.query<{ id: string; transcript_json: unknown; status: string }>(
      `SELECT id, transcript_json, status
       FROM simulation_sessions
       WHERE id = $1 AND seller_id = $2
       LIMIT 1
       FOR UPDATE`,
      [simulationSessionId, seller.id]
    );
    const sessionRow = storedSession.rows[0];
    if (!sessionRow) throw new Error("Sessao de simulacao nao encontrada para este vendedor.");

    const priorEvaluation = await client.query<{ id: string }>(
      "SELECT id FROM simulation_evaluations WHERE session_id = $1 LIMIT 1",
      [sessionRow.id]
    );
    if (priorEvaluation.rows[0]) throw new Error("Sessao de simulacao ja avaliada.");

    const transcript = safeTranscriptArray(sessionRow.transcript_json);
    if (transcript.length === 0) throw new Error("Sessao de simulacao sem conversa registrada.");
    assertTranscriptReadyForEvaluation(transcript);

    await client.query(
      `UPDATE simulation_sessions
       SET status = 'finished', finished_at = COALESCE(finished_at, now())
       WHERE id = $1`,
      [sessionRow.id]
    );

    await client.query(
      `INSERT INTO simulation_evaluations
        (session_id, seller_id, score_total, scores_json, approved, level_detected, strengths_json, improvements_json, compliance_violations_json, next_action, raw_ai_json)
       VALUES ($1, $2, $3, $4::jsonb, $5, $6, $7::jsonb, $8::jsonb, $9::jsonb, $10, $11::jsonb)`,
      [
        sessionRow.id,
        seller.id,
        report.score_total,
        JSON.stringify(report.scores),
        report.aprovado,
        report.nivel,
        JSON.stringify(report.pontos_fortes),
        JSON.stringify(report.pontos_a_melhorar),
        JSON.stringify(report.violacoes_compliance),
        report.proxima_acao,
        JSON.stringify(report),
      ]
    );

    const nextScore = Math.max(seller.scoreTotal, report.score_total);
    const recalculatedAccess = getLeadAccess({ ...seller, scoreTotal: nextScore });
    const nextDailyLimit = typeof recalculatedAccess.dailyLimit === "number" ? recalculatedAccess.dailyLimit : 99;
    const nextSeller: Seller = {
      ...seller,
      scoreTotal: nextScore,
      currentLevel: recalculatedAccess.level.id,
      dailyLeadLimit: nextDailyLimit,
      simulationsPassed: seller.simulationsPassed + (report.aprovado ? 1 : 0),
      complianceViolations: seller.complianceViolations + report.violacoes_compliance.length,
    };

    await client.query(
      `UPDATE sellers
       SET score_total = GREATEST(score_total, $2),
        current_level = $5,
        daily_lead_limit = $6,
        simulations_passed = simulations_passed + CASE WHEN $3 THEN 1 ELSE 0 END,
        compliance_violations = compliance_violations + $4
       WHERE id = $1`,
      [
        seller.id,
        report.score_total,
        report.aprovado,
        report.violacoes_compliance.length,
        recalculatedAccess.level.id,
        nextDailyLimit,
      ]
    );
    await persistSellerApproval(client, seller.id, nextSeller, "Recalculo automatico por simulacao persistida.");

    await client.query(
      `INSERT INTO seller_score_events (seller_id, source_type, source_id, delta, score_after, reason)
       VALUES ($1, 'simulation', $2, $3, $4, $5)`,
      [
        seller.id,
        sessionRow.id,
        report.score_total - seller.scoreTotal,
        nextScore,
        report.aprovado ? "Simulacao aprovada" : "Simulacao finalizada com pontos de melhoria",
      ]
    );
  });
}

function transcriptJsonToText(transcriptJson: unknown) {
  return safeTranscriptArray(transcriptJson)
    .map((message) => {
      const label = message.role === "user" ? "Vendedor" : "Cliente";
      const text = getTextFromStoredMessage(message);
      return text ? `${label}: ${text}` : "";
    })
    .filter(Boolean)
    .join("\n");
}

type StoredSimulationMessage = {
  id?: string;
  role: "user" | "assistant";
  parts: Array<{ type: "text"; text: string }>;
};

function getTextFromStoredMessage(message: StoredSimulationMessage) {
  return message.parts
    .filter((part) => part.type === "text")
    .map((part) => part.text.trim())
    .filter(Boolean)
    .join(" ");
}

function storedMessage(role: "user" | "assistant", text: string, idPrefix: string): StoredSimulationMessage {
  return {
    id: `${idPrefix}-${crypto.randomUUID()}`,
    role,
    parts: [{ type: "text", text }],
  };
}

function latestUserTextFromClientMessages(messages: unknown[]) {
  for (const message of [...messages].reverse()) {
    if (!message || typeof message !== "object") continue;
    const item = message as StoredSimulationMessage;
    if (item.role !== "user" || !Array.isArray(item.parts)) continue;
    const text = getTextFromStoredMessage(item);
    if (text) return text;
  }
  throw new Error("Envie uma mensagem do vendedor antes de acionar a simulacao.");
}

function safeTranscriptArray(transcriptJson: unknown): StoredSimulationMessage[] {
  if (!Array.isArray(transcriptJson)) return [];
  return transcriptJson.filter((message): message is StoredSimulationMessage => {
    if (!message || typeof message !== "object") return false;
    const item = message as StoredSimulationMessage;
    return (item.role === "user" || item.role === "assistant") && Array.isArray(item.parts);
  });
}

function assertTranscriptReadyForEvaluation(transcript: StoredSimulationMessage[]) {
  const userMessages = transcript.filter((message) => message.role === "user" && getTextFromStoredMessage(message));
  const assistantMessages = transcript.filter((message) => message.role === "assistant" && getTextFromStoredMessage(message));
  if (userMessages.length === 0) throw new Error("Sessao de simulacao sem mensagem do vendedor.");
  if (assistantMessages.length < 2) {
    throw new Error("Aguarde a resposta final do cliente IA antes de avaliar a simulacao.");
  }
}

function truncateOperationalText(value: string | undefined, limit = 500) {
  if (!value) return null;
  const compact = value.replace(/\s+/g, " ").trim();
  if (/sk-|bearer|authorization|openai_api_key|vendedor:|cliente:|prompt|transcript/i.test(compact)) {
    return "operational_error";
  }
  return compact.length > limit ? `${compact.slice(0, limit)}...` : compact;
}

export async function appendSimulationAssistantMessage(
  session: AcademySession,
  simulationSessionId: string,
  text: string
) {
  if (!isAcademyDatabaseConfigured() || !text.trim()) return;
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  await transaction(async (client) => {
    const storedSession = await client.query<{ transcript_json: unknown; status: string }>(
      `SELECT transcript_json, status
       FROM simulation_sessions
       WHERE id = $1 AND seller_id = $2
       LIMIT 1
       FOR UPDATE`,
      [simulationSessionId, seller.id]
    );
    const sessionRow = storedSession.rows[0];
    if (!sessionRow) throw new Error("Sessao de simulacao nao pertence a este vendedor.");
    if (sessionRow.status === "finished") return;
    const transcript = safeTranscriptArray(sessionRow.transcript_json);
    const alreadyAppended = transcript.some((message) => {
      if (!message || typeof message !== "object") return false;
      const item = message as { role?: string; parts?: Array<{ type?: string; text?: string }> };
      return item.role === "assistant" && item.parts?.some((part) => part.type === "text" && part.text === text);
    });
    if (alreadyAppended) return;

    await client.query(
      `UPDATE simulation_sessions
       SET transcript_json = $2::jsonb, status = 'in_progress'
       WHERE id = $1`,
      [
        simulationSessionId,
        JSON.stringify([
          ...transcript,
          {
            id: `assistant-${Date.now()}`,
            role: "assistant",
            parts: [{ type: "text", text }],
          },
        ]),
      ]
    );
  });
}

export async function logAiGenerationForSession(
  session: AcademySession | null,
  input: {
    feature: string;
    sessionId?: string | null;
    model?: string | null;
    status: "success" | "error" | "skipped";
    errorMessage?: string;
    metadata?: Record<string, unknown>;
  }
) {
  if (!isAcademyDatabaseConfigured()) return;
  try {
    const seller = session ? await getSellerForSession(session) : null;
    await query(
      `INSERT INTO ai_generation_logs
        (seller_id, session_id, feature, model, status, error_message, metadata)
       VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb)`,
      [
        seller?.id ?? null,
        input.sessionId ?? null,
        input.feature,
        input.model ?? null,
        input.status,
        truncateOperationalText(input.errorMessage),
        JSON.stringify(input.metadata ?? {}),
      ]
    );
  } catch (error) {
    console.error("ai_generation_log_failed", {
      feature: input.feature,
      status: input.status,
      error: error instanceof Error ? error.message : "unknown",
    });
  }
}

export async function upsertSimulationSessionTranscript(
  session: AcademySession,
  simulationExternalId: string,
  simulationSessionId: string | undefined,
  transcriptJson: unknown[]
) {
  if (!isAcademyDatabaseConfigured()) return null;
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  const latestUserText = latestUserTextFromClientMessages(transcriptJson);

  return transaction(async (client) => {
    const simulation = await client.query<{ id: string; opening_message: string }>(
      "SELECT id, opening_message FROM simulations WHERE external_id = $1 LIMIT 1",
      [simulationExternalId]
    );
    const simulationId = simulation.rows[0]?.id;
    if (!simulationId) throw new Error("Simulacao nao encontrada.");
    const openingMessage = simulation.rows[0]?.opening_message ?? "";

    if (simulationSessionId) {
      const existing = await client.query<{ id: string; transcript_json: unknown; status: string }>(
        "SELECT id, transcript_json, status FROM simulation_sessions WHERE id = $1 AND seller_id = $2 LIMIT 1 FOR UPDATE",
        [simulationSessionId, seller.id]
      );
      const existingSession = existing.rows[0];
      if (!existingSession) throw new Error("Sessao de simulacao nao pertence a este vendedor.");
      if (existingSession.status === "finished") throw new Error("Sessao de simulacao ja finalizada.");
      const nextTranscript = [
        ...safeTranscriptArray(existingSession.transcript_json),
        storedMessage("user", latestUserText, "seller"),
      ];
      await client.query(
        `UPDATE simulation_sessions
         SET transcript_json = $2::jsonb, status = 'in_progress'
         WHERE id = $1`,
        [simulationSessionId, JSON.stringify(nextTranscript)]
      );
      return { id: simulationSessionId, transcript: nextTranscript };
    }

    const initialTranscript = [
      ...(openingMessage ? [storedMessage("assistant", openingMessage, "opening")] : []),
      storedMessage("user", latestUserText, "seller"),
    ];
    const created = await client.query<{ id: string }>(
      `INSERT INTO simulation_sessions (seller_id, simulation_id, status, transcript_json)
       VALUES ($1, $2, 'in_progress', $3::jsonb)
       RETURNING id`,
      [seller.id, simulationId, JSON.stringify(initialTranscript)]
    );
    const id = created.rows[0]?.id ?? null;
    return id ? { id, transcript: initialTranscript } : null;
  });
}

export async function getSimulationTranscriptForStoredSession(session: AcademySession, simulationSessionId: string) {
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  const storedSession = await query<{ transcript_json: unknown }>(
    `SELECT transcript_json
     FROM simulation_sessions
     WHERE id = $1 AND seller_id = $2
     LIMIT 1`,
    [simulationSessionId, seller.id]
  );
  const transcript = transcriptJsonToText(storedSession.rows[0]?.transcript_json);
  if (!transcript) throw new Error("Sessao de simulacao sem conversa registrada.");
  return transcript;
}

function toSimulationSessionMessages(transcriptJson: unknown): SimulationSessionSummary["messages"] {
  return safeTranscriptArray(transcriptJson)
    .map((message, index) => ({
      id: message.id ?? `${message.role}-${index}`,
      role: message.role,
      text: getTextFromStoredMessage(message),
    }))
    .filter((message) => Boolean(message.text));
}

export async function listSimulationSessionsForSession(
  session: AcademySession,
  simulationExternalId: string
): Promise<SimulationSessionSummary[]> {
  if (!isAcademyDatabaseConfigured()) return [];
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  const result = await query<{
    id: string;
    external_id: string;
    title: string;
    status: string;
    transcript_json: unknown;
    started_at: string;
    finished_at: string | null;
    raw_ai_json: unknown;
  }>(
    `SELECT ss.id,
            sim.external_id,
            sim.title,
            ss.status,
            ss.transcript_json,
            ss.started_at,
            ss.finished_at,
            evaluation.raw_ai_json
       FROM simulation_sessions ss
       JOIN simulations sim ON sim.id = ss.simulation_id
       LEFT JOIN simulation_evaluations evaluation ON evaluation.session_id = ss.id
      WHERE ss.seller_id = $1
        AND sim.external_id = $2
      ORDER BY CASE WHEN ss.status IN ('started', 'in_progress') THEN 0 ELSE 1 END,
               ss.started_at DESC
      LIMIT 30`,
    [seller.id, simulationExternalId]
  );

  return result.rows.map((row) => ({
    id: row.id,
    simulationId: row.external_id,
    simulationTitle: row.title,
    status: row.status === "finished" ? "finished" : row.status === "started" ? "started" : "in_progress",
    startedAt: row.started_at,
    finishedAt: row.finished_at ?? undefined,
    messages: toSimulationSessionMessages(row.transcript_json),
    report: row.raw_ai_json && typeof row.raw_ai_json === "object" ? row.raw_ai_json as EvaluationReport : undefined,
  }));
}

export async function createSimulationSession(session: AcademySession, simulationExternalId: string) {
  if (!isAcademyDatabaseConfigured()) return null;
  await ensureCatalogSeeded();
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);

  return transaction(async (client) => {
    const simulation = await client.query<{ id: string; title: string; opening_message: string }>(
      "SELECT id, title, opening_message FROM simulations WHERE external_id = $1 LIMIT 1",
      [simulationExternalId]
    );
    const simulationRow = simulation.rows[0];
    if (!simulationRow) throw new Error("Simulacao nao encontrada.");

    const transcript = simulationRow.opening_message
      ? [storedMessage("assistant", simulationRow.opening_message, "opening")]
      : [];
    const created = await client.query<{ id: string; started_at: string }>(
      `INSERT INTO simulation_sessions (seller_id, simulation_id, status, transcript_json)
       VALUES ($1, $2, 'in_progress', $3::jsonb)
       RETURNING id, started_at`,
      [seller.id, simulationRow.id, JSON.stringify(transcript)]
    );
    const sessionRow = created.rows[0];
    if (!sessionRow) return null;

    return {
      id: sessionRow.id,
      simulationId: simulationExternalId,
      simulationTitle: simulationRow.title,
      status: "in_progress" as const,
      startedAt: sessionRow.started_at,
      messages: toSimulationSessionMessages(transcript),
    } satisfies SimulationSessionSummary;
  });
}

export async function saveCrmRecordForSession(session: AcademySession, leadId: string, record: CrmRecord, completed: boolean) {
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
  await transaction(async (client) => {
    const assignedLead = await client.query<{ id: string }>(
      `SELECT id
       FROM leads
       WHERE id = $1 AND assigned_to = $2
       LIMIT 1`,
      [leadId, seller.id]
    );
    if (!assignedLead.rows[0]) {
      throw new Error("Lead nao atribuido a este vendedor.");
    }

    await client.query(
      `INSERT INTO crm_records
        (lead_id, seller_id, lead_type, lives_count, main_pain, indicated_product, main_objection, presented_price, next_step, follow_up_date, conversation_summary, completed)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)`,
      [
        leadId,
        seller.id,
        record.leadType,
        record.livesCount || 0,
        record.mainPain,
        record.indicatedProduct,
        record.mainObjection,
        record.presentedPrice,
        record.nextStep,
        record.followUpDate,
        record.conversationSummary,
        completed,
      ]
    );

    const crmUpdate = await client.query<{ crm_completion_rate: string }>(
      `WITH crm_stats AS (
         SELECT COALESCE((count(*) FILTER (WHERE completed = true)::numeric / NULLIF(count(*)::numeric, 0)) * 100, 0) AS completion
         FROM crm_records
         WHERE seller_id = $1
       )
       UPDATE sellers
       SET crm_completion_rate = crm_stats.completion,
        daily_lead_limit = CASE WHEN crm_stats.completion < 100 THEN LEAST(daily_lead_limit, 3) ELSE daily_lead_limit END
       FROM crm_stats
       WHERE sellers.id = $1
       RETURNING crm_completion_rate, daily_lead_limit`,
      [seller.id]
    );
    const updatedSeller: Seller = {
      ...seller,
      crmCompletionRate: Math.round(Number(crmUpdate.rows[0]?.crm_completion_rate ?? seller.crmCompletionRate)),
    };
    await persistSellerApproval(client, seller.id, updatedSeller, "Recalculo automatico por CRM.");
  });
}

export async function markLessonWatchedForSession(
  session: AcademySession,
  moduleSlugOrId: string,
  lessonExternalId: string
) {
  await ensureCatalogSeeded();
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);

  return transaction(async (client) => {
    const lesson = await client.query<{ module_id: string; lesson_id: string; status: string }>(
      `SELECT module.id AS module_id,
         lesson.id AS lesson_id,
         COALESCE(module_progress.status, CASE WHEN module."order" = 1 THEN 'in_progress' ELSE 'locked' END) AS status
       FROM training_modules module
       JOIN lessons lesson ON lesson.module_id = module.id
       LEFT JOIN seller_module_progress module_progress
         ON module_progress.module_id = module.id AND module_progress.seller_id = $3
       WHERE (module.slug = $1 OR module.external_id = $1)
         AND lesson.external_id = $2
       LIMIT 1`,
      [moduleSlugOrId, lessonExternalId, seller.id]
    );
    const lessonRow = lesson.rows[0];
    if (!lessonRow) throw new Error("Aula nao encontrada neste modulo.");
    if (lessonRow.status === "locked") throw new Error("Modulo bloqueado. Conclua as etapas anteriores primeiro.");

    await client.query(
      `INSERT INTO seller_lesson_progress (seller_id, lesson_id)
       VALUES ($1, $2)
       ON CONFLICT (seller_id, lesson_id) DO UPDATE SET watched_at = seller_lesson_progress.watched_at`,
      [seller.id, lessonRow.lesson_id]
    );

    await client.query(
      `WITH lesson_stats AS (
         SELECT count(lesson.id)::numeric AS total_lessons,
           count(watched.id)::numeric AS watched_lessons
         FROM lessons lesson
         LEFT JOIN seller_lesson_progress watched
           ON watched.lesson_id = lesson.id AND watched.seller_id = $1
         WHERE lesson.module_id = $2
       )
       UPDATE seller_module_progress module_progress
       SET progress = GREATEST(
         module_progress.progress,
         LEAST(90, CEIL((lesson_stats.watched_lessons / NULLIF(lesson_stats.total_lessons, 0)) * 90)::int)
       ),
       status = CASE WHEN module_progress.status = 'locked' THEN 'in_progress' ELSE module_progress.status END,
       updated_at = now()
       FROM lesson_stats
       WHERE module_progress.seller_id = $1 AND module_progress.module_id = $2`,
      [seller.id, lessonRow.module_id]
    );

    return { watched: true };
  });
}

export async function completeModuleForSession(session: AcademySession, moduleSlugOrId: string) {
  await ensureCatalogSeeded();
  const seller = (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);

  return transaction(async (client) => {
    const moduleResult = await client.query<{ id: string; order: number; title: string; status: string }>(
      `SELECT tm.id,
        tm."order",
        tm.title,
        COALESCE(smp.status, CASE WHEN tm."order" = 1 THEN 'in_progress' ELSE 'locked' END) AS status
       FROM training_modules tm
       LEFT JOIN seller_module_progress smp ON smp.module_id = tm.id AND smp.seller_id = $2
       WHERE tm.slug = $1 OR tm.external_id = $1 OR tm.id::text = $1
       LIMIT 1`,
      [moduleSlugOrId, seller.id]
    );
    const moduleRow = moduleResult.rows[0];
    if (!moduleRow) throw new Error("Modulo nao encontrado.");
    if (moduleRow.status === "locked") throw new Error("Modulo bloqueado. Conclua as etapas anteriores primeiro.");

    const previousIncomplete = await client.query<{ title: string }>(
      `SELECT tm.title
       FROM training_modules tm
       LEFT JOIN seller_module_progress smp ON smp.module_id = tm.id AND smp.seller_id = $2
       WHERE tm."order" < $1
        AND COALESCE(smp.status, 'locked') <> 'completed'
       ORDER BY tm."order"
       LIMIT 1`,
      [moduleRow.order, seller.id]
    );
    if (previousIncomplete.rows[0]) {
      throw new Error(`Conclua antes o modulo anterior: ${previousIncomplete.rows[0].title}.`);
    }

    const lessonCoverage = await client.query<{ total_lessons: number; watched_lessons: number }>(
      `SELECT count(lesson.id)::int AS total_lessons,
         count(watched.id)::int AS watched_lessons
       FROM lessons lesson
       LEFT JOIN seller_lesson_progress watched
         ON watched.lesson_id = lesson.id AND watched.seller_id = $1
       WHERE lesson.module_id = $2`,
      [seller.id, moduleRow.id]
    );
    const coverage = lessonCoverage.rows[0];
    if (coverage && coverage.total_lessons > coverage.watched_lessons) {
      throw new Error(`Assista as ${coverage.total_lessons - coverage.watched_lessons} aula(s) restante(s) antes de concluir este modulo.`);
    }

    await client.query(
      `INSERT INTO seller_module_progress (seller_id, module_id, status, progress, score, completed_at)
       VALUES ($1, $2, 'completed', 100, 100, now())
       ON CONFLICT (seller_id, module_id) DO UPDATE SET
        status = 'completed',
        progress = 100,
        score = GREATEST(seller_module_progress.score, 100),
        completed_at = COALESCE(seller_module_progress.completed_at, now()),
        updated_at = now()`,
      [seller.id, moduleRow.id]
    );

    const nextModule = await client.query<{ id: string }>(
      `SELECT id
       FROM training_modules
       WHERE "order" > $1
       ORDER BY "order"
       LIMIT 1`,
      [moduleRow.order]
    );
    if (nextModule.rows[0]) {
      await client.query(
        `INSERT INTO seller_module_progress (seller_id, module_id, status, progress)
         VALUES ($1, $2, 'in_progress', 0)
         ON CONFLICT (seller_id, module_id) DO UPDATE SET
          status = CASE
            WHEN seller_module_progress.status = 'locked' THEN 'in_progress'
            ELSE seller_module_progress.status
          END,
          updated_at = now()`,
        [seller.id, nextModule.rows[0].id]
      );
    }

    await client.query(
      `INSERT INTO seller_score_events (seller_id, source_type, source_id, delta, score_after, reason)
       VALUES ($1, 'module', $2, 0, $3, $4)`,
      [seller.id, moduleRow.id, seller.scoreTotal, `Modulo concluido: ${moduleRow.title}`]
    );

    return { completed: true, moduleId: moduleRow.id, nextUnlocked: Boolean(nextModule.rows[0]) };
  });
}

export async function logAdminAction(
  actorCentralUserId: string,
  action: string,
  reason: string,
  targetSellerId?: string,
  metadata: Record<string, unknown> = {}
) {
  await query(
    `INSERT INTO admin_audit_logs (actor_central_user_id, target_seller_id, action, reason, metadata)
     VALUES ($1, $2, $3, $4, $5::jsonb)`,
    [actorCentralUserId, targetSellerId ?? null, action, reason, JSON.stringify(metadata)]
  );
}

export async function runRootStudentAction(
  actorCentralUserId: string,
  targetSellerId: string,
  action: string,
  payload: Record<string, unknown> = {}
) {
  const actionReason =
    typeof payload.reason === "string"
      ? payload.reason
      : typeof payload.approvedReason === "string"
      ? payload.approvedReason
      : "Acao executada pelo root admin.";

  const allowed = new Set([
    "block",
    "unblock",
    "approve",
    "revoke-approval",
    "recalculate-score",
    "reset-score",
    "require-retraining",
    "adjust-lead-limit",
    "certification",
  ]);
  if (!allowed.has(action)) throw new Error("Acao root admin invalida.");

  await transaction(async (client) => {
    if (action === "block") {
      await client.query("UPDATE sellers SET blocked_until = now() + interval '24 hours', daily_lead_limit = 0 WHERE id = $1", [targetSellerId]);
    }
    if (action === "unblock") {
      await client.query("UPDATE sellers SET blocked_until = NULL WHERE id = $1", [targetSellerId]);
    }
    if (action === "approve") {
      await client.query(
        "UPDATE sellers SET approved = true, approved_at = COALESCE(approved_at, now()), approved_by = $2, approved_reason = $3 WHERE id = $1",
        [targetSellerId, actorCentralUserId, actionReason]
      );
    }
    if (action === "revoke-approval") {
      await client.query(
        "UPDATE sellers SET approved = false, approved_at = NULL, approved_reason = $2, approved_by = $3 WHERE id = $1",
        [targetSellerId, actionReason, actorCentralUserId]
      );
    }
    if (action === "recalculate-score") {
      const sellerResult = await client.query<SellerRow>(
        `SELECT s.*, p.central_user_id, p.name, p.email, p.role
         FROM sellers s JOIN profiles p ON p.id = s.profile_id
         WHERE s.id = $1`,
        [targetSellerId]
      );
      const seller = sellerResult.rows[0] ? toSeller(sellerResult.rows[0]) : null;
      if (seller) {
        const access = getLeadAccess(seller);
        const nextSeller: Seller = {
          ...seller,
          currentLevel: access.level.id,
          dailyLeadLimit: typeof access.dailyLimit === "number" ? access.dailyLimit : 99,
        };
        await client.query("UPDATE sellers SET current_level = $2, daily_lead_limit = $3 WHERE id = $1", [
          targetSellerId,
          access.level.id,
          typeof access.dailyLimit === "number" ? access.dailyLimit : 99,
        ]);
        await persistSellerApproval(client, targetSellerId, nextSeller, "Recalculo manual da root admin.");
      }
    }
    if (action === "reset-score") {
      const sellerResult = await client.query<SellerRow>(
        `SELECT s.*, p.central_user_id, p.name, p.email, p.role
         FROM sellers s
         JOIN profiles p ON p.id = s.profile_id
         WHERE s.id = $1
         FOR UPDATE`,
        [targetSellerId]
      );
      const seller = sellerResult.rows[0] ? toSeller(sellerResult.rows[0]) : null;
      if (!seller) throw new Error("Aluno nao encontrado.");

      await client.query(
        `UPDATE sellers
         SET score_total = 0,
          current_level = 0,
          daily_lead_limit = 0,
          approved = false,
          approved_at = NULL,
          approved_by = $2,
          approved_reason = $3
         WHERE id = $1`,
        [targetSellerId, actorCentralUserId, actionReason]
      );
      await client.query(
        `INSERT INTO seller_score_events (seller_id, source_type, delta, score_after, reason)
         VALUES ($1, 'admin', $2, 0, $3)`,
        [targetSellerId, -seller.scoreTotal, `Score resetado pela root admin: ${actionReason}`]
      );
    }
    if (action === "require-retraining") {
      await client.query(
        `INSERT INTO seller_training_plans (seller_id, title, items_json)
         VALUES ($1, 'Retreinamento exigido pelo root admin', $2::jsonb)`,
        [targetSellerId, JSON.stringify([{ title: "Revisar compliance", status: "pending" }, { title: "Refazer simulacao", status: "pending" }])]
      );
    }
    if (action === "adjust-lead-limit") {
      const limit = Number(payload.limit ?? 0);
      await client.query("UPDATE sellers SET daily_lead_limit = $2 WHERE id = $1", [targetSellerId, Number.isFinite(limit) ? limit : 0]);
    }
    if (action === "certification") {
      const certified = payload.certified !== false;
      await client.query("UPDATE sellers SET certified_at = CASE WHEN $2 THEN now() ELSE NULL END WHERE id = $1", [targetSellerId, certified]);
    }

    await client.query(
      `INSERT INTO admin_audit_logs (actor_central_user_id, target_seller_id, action, reason, metadata)
       VALUES ($1, $2, $3, $4, $5::jsonb)`,
      [actorCentralUserId, targetSellerId, action, actionReason, JSON.stringify(payload)]
    );
  });
}

export const academyRepository = {
  ensureCatalogSeeded,
  syncCentralUserToAcademy,
  getSellerByUserId,
  getSellerForSession,
  getSellerById,
  getAdminStudentDetail,
  getAcademyBootstrap,
  saveQuizAttemptForSession,
  saveConversationReviewForSession,
  saveSimulationEvaluationForSession,
  saveSimulationEvaluationForStoredSession,
  appendSimulationAssistantMessage,
  logAiGenerationForSession,
  upsertSimulationSessionTranscript,
  getSimulationTranscriptForStoredSession,
  listSimulationSessionsForSession,
  createSimulationSession,
  markLessonWatchedForSession,
  saveCrmRecordForSession,
  listApprovedActiveSellersForEva,
  completeModuleForSession,
  logAdminAction,
  runRootStudentAction,
};

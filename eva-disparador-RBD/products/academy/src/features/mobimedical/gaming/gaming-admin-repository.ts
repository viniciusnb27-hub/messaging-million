import "server-only";

import { createHash } from "node:crypto";
import { isAcademyDatabaseConfigured, query, transaction } from "@/lib/db/client";
import { kitchenMission } from "@/features/mobimedical/gaming/mission-definition";
import { gameMissionDefinitionSchema } from "@/features/mobimedical/gaming/mission-schema";
import type { GameMissionDefinition } from "@/features/mobimedical/gaming/types";

export type GameMissionAdminVersion = {
  id: string;
  externalId: string;
  version: number;
  title: string;
  district: string;
  status: "draft" | "published" | "archived";
  definition: GameMissionDefinition;
  contentHash?: string;
  publishedAt?: string;
  createdBy?: string;
  updatedAt: string;
};

export type GameAnalyticsSummary = {
  activeSessions: number;
  completedSessions: number;
  averageScore: number;
  practiceAttempts: number;
  criticalComplianceEvents: number;
  fallbackActivations: number;
};

type AdminMissionRow = {
  id: string;
  external_id: string;
  version: number;
  title: string;
  district: string;
  status: GameMissionAdminVersion["status"];
  definition_json: unknown;
  content_hash: string | null;
  published_at: Date | string | null;
  created_by: string | null;
  updated_at: Date | string;
};

function toIso(value: Date | string | null | undefined) {
  return value ? new Date(value).toISOString() : undefined;
}

function toAdminVersion(row: AdminMissionRow): GameMissionAdminVersion {
  const parsed = gameMissionDefinitionSchema.safeParse(row.definition_json);
  const definition = parsed.success
    ? parsed.data
    : row.external_id === kitchenMission.externalId
      ? { ...kitchenMission, version: row.version }
      : gameMissionDefinitionSchema.parse(row.definition_json);
  return {
    id: row.id,
    externalId: row.external_id,
    version: row.version,
    title: row.title,
    district: row.district,
    status: row.status,
    definition,
    contentHash: row.content_hash ?? undefined,
    publishedAt: toIso(row.published_at),
    createdBy: row.created_by ?? undefined,
    updatedAt: toIso(row.updated_at) ?? new Date().toISOString(),
  };
}

function hashDefinition(definition: GameMissionDefinition) {
  return createHash("sha256").update(JSON.stringify(definition)).digest("hex");
}

async function audit(actorCentralUserId: string, action: string, reason: string, metadata: Record<string, unknown>) {
  await query(
    `INSERT INTO admin_audit_logs (actor_central_user_id, action, reason, metadata)
     VALUES ($1, $2, $3, $4::jsonb)`,
    [actorCentralUserId, action, reason, JSON.stringify(metadata)]
  );
}

export async function listGameMissionVersions() {
  if (!isAcademyDatabaseConfigured()) {
    return [{
      id: "local-kitchen-v1",
      externalId: kitchenMission.externalId,
      version: kitchenMission.version,
      title: kitchenMission.title,
      district: kitchenMission.district,
      status: "published" as const,
      definition: kitchenMission,
      contentHash: hashDefinition(kitchenMission),
      updatedAt: new Date(0).toISOString(),
    }];
  }
  const result = await query<AdminMissionRow>(
    `SELECT id, external_id, version, title, district, status, definition_json,
            content_hash, published_at, created_by, updated_at
     FROM game_missions
     ORDER BY external_id, version DESC`
  );
  return result.rows.map(toAdminVersion);
}

export async function getGameAnalyticsSummary(): Promise<GameAnalyticsSummary> {
  if (!isAcademyDatabaseConfigured()) {
    return { activeSessions: 0, completedSessions: 0, averageScore: 0, practiceAttempts: 0, criticalComplianceEvents: 0, fallbackActivations: 0 };
  }
  const result = await query<{
    active_sessions: number;
    completed_sessions: number;
    average_score: number;
    practice_attempts: number;
    critical_compliance_events: number;
    fallback_activations: number;
  }>(
    `SELECT
       (SELECT COUNT(*)::int FROM game_sessions WHERE status = 'in_progress') AS active_sessions,
       (SELECT COUNT(*)::int FROM game_sessions WHERE status = 'completed') AS completed_sessions,
       (SELECT COALESCE(ROUND(AVG(score_total)), 0)::int FROM game_sessions WHERE status = 'completed') AS average_score,
       (SELECT COUNT(*)::int FROM game_practice_attempts) AS practice_attempts,
       (SELECT COUNT(*)::int FROM game_analytics_events WHERE event_name = 'critical_compliance_error') AS critical_compliance_events,
       (SELECT COUNT(*)::int FROM game_analytics_events WHERE event_name = 'game_fallback_activated') AS fallback_activations`
  );
  const row = result.rows[0];
  return {
    activeSessions: Number(row?.active_sessions ?? 0),
    completedSessions: Number(row?.completed_sessions ?? 0),
    averageScore: Number(row?.average_score ?? 0),
    practiceAttempts: Number(row?.practice_attempts ?? 0),
    criticalComplianceEvents: Number(row?.critical_compliance_events ?? 0),
    fallbackActivations: Number(row?.fallback_activations ?? 0),
  };
}

export async function createGameMissionDraft(actorCentralUserId: string, sourceMissionId?: string) {
  if (!isAcademyDatabaseConfigured()) throw new Error("Banco do Academy não configurado para edição de missões.");
  return transaction(async (client) => {
    const source = sourceMissionId
      ? await client.query<AdminMissionRow>(
        `SELECT id, external_id, version, title, district, status, definition_json,
                content_hash, published_at, created_by, updated_at
         FROM game_missions WHERE id = $1 FOR SHARE`,
        [sourceMissionId]
      )
      : await client.query<AdminMissionRow>(
        `SELECT id, external_id, version, title, district, status, definition_json,
                content_hash, published_at, created_by, updated_at
         FROM game_missions
         WHERE status = 'published'
         ORDER BY published_at DESC LIMIT 1 FOR SHARE`
      );
    if (!source.rows[0]) throw new Error("Versão de origem não encontrada.");
    const parsedSource = gameMissionDefinitionSchema.safeParse(source.rows[0].definition_json);
    const sourceDefinition = parsedSource.success
      ? parsedSource.data
      : source.rows[0].external_id === kitchenMission.externalId
        ? { ...kitchenMission, version: source.rows[0].version }
        : gameMissionDefinitionSchema.parse(source.rows[0].definition_json);
    const versionResult = await client.query<{ next_version: number }>(
      `SELECT COALESCE(MAX(version), 0) + 1 AS next_version
       FROM game_missions WHERE external_id = $1`,
      [source.rows[0].external_id]
    );
    const nextVersion = Number(versionResult.rows[0]?.next_version ?? sourceDefinition.version + 1);
    const definition = gameMissionDefinitionSchema.parse({ ...sourceDefinition, version: nextVersion });
    const inserted = await client.query<AdminMissionRow>(
      `INSERT INTO game_missions
         (external_id, company_id, title, district, description, version, status,
          definition_json, content_hash, created_by)
       VALUES ($1, 'mobimedical', $2, $3, $4, $5, 'draft', $6::jsonb, $7, $8)
       RETURNING id, external_id, version, title, district, status, definition_json,
                 content_hash, published_at, created_by, updated_at`,
      [definition.externalId, definition.title, definition.district, definition.description, nextVersion, JSON.stringify(definition), hashDefinition(definition), actorCentralUserId]
    );
    await client.query(
      `INSERT INTO admin_audit_logs (actor_central_user_id, action, reason, metadata)
       VALUES ($1, 'gaming_mission_draft_created', 'Nova versão de missão criada como rascunho.', $2::jsonb)`,
      [actorCentralUserId, JSON.stringify({ missionId: inserted.rows[0].id, externalId: definition.externalId, version: nextVersion, sourceMissionId: source.rows[0].id })]
    );
    return toAdminVersion(inserted.rows[0]);
  });
}

export async function updateGameMissionDraft(
  actorCentralUserId: string,
  missionId: string,
  input: unknown
) {
  if (!isAcademyDatabaseConfigured()) throw new Error("Banco do Academy não configurado para edição de missões.");
  const definition = gameMissionDefinitionSchema.parse(input);
  const result = await query<AdminMissionRow>(
    `UPDATE game_missions SET
       title = $3,
       district = $4,
       description = $5,
       definition_json = $6::jsonb,
       content_hash = $7
     WHERE id = $1 AND status = 'draft' AND external_id = $2 AND version = $8
     RETURNING id, external_id, version, title, district, status, definition_json,
               content_hash, published_at, created_by, updated_at`,
    [missionId, definition.externalId, definition.title, definition.district, definition.description, JSON.stringify(definition), hashDefinition(definition), definition.version]
  );
  if (!result.rows[0]) throw new Error("Somente rascunhos podem ser alterados, mantendo identidade e versão.");
  await audit(actorCentralUserId, "gaming_mission_draft_updated", "Definição de missão validada e salva.", { missionId, externalId: definition.externalId, version: definition.version });
  return toAdminVersion(result.rows[0]);
}

export async function publishGameMissionDraft(actorCentralUserId: string, missionId: string) {
  if (!isAcademyDatabaseConfigured()) throw new Error("Banco do Academy não configurado para publicação.");
  return transaction(async (client) => {
    const draft = await client.query<AdminMissionRow>(
      `SELECT id, external_id, version, title, district, status, definition_json,
              content_hash, published_at, created_by, updated_at
       FROM game_missions WHERE id = $1 FOR UPDATE`,
      [missionId]
    );
    if (!draft.rows[0] || draft.rows[0].status !== "draft") throw new Error("Rascunho não encontrado para publicação.");
    const definition = gameMissionDefinitionSchema.parse(draft.rows[0].definition_json);
    await client.query(
      `UPDATE game_missions SET status = 'archived'
       WHERE external_id = $1 AND status = 'published'`,
      [draft.rows[0].external_id]
    );
    const published = await client.query<AdminMissionRow>(
      `UPDATE game_missions SET status = 'published', published_at = now(), content_hash = $2
       WHERE id = $1
       RETURNING id, external_id, version, title, district, status, definition_json,
                 content_hash, published_at, created_by, updated_at`,
      [missionId, hashDefinition(definition)]
    );
    await client.query(
      `INSERT INTO admin_audit_logs (actor_central_user_id, action, reason, metadata)
       VALUES ($1, 'gaming_mission_published', 'Nova versão de missão publicada.', $2::jsonb)`,
      [actorCentralUserId, JSON.stringify({ missionId, externalId: definition.externalId, version: definition.version, contentHash: hashDefinition(definition) })]
    );
    return toAdminVersion(published.rows[0]);
  });
}

export async function archiveGameMissionVersion(actorCentralUserId: string, missionId: string) {
  if (!isAcademyDatabaseConfigured()) throw new Error("Banco do Academy não configurado para arquivamento.");
  const result = await query<AdminMissionRow>(
    `UPDATE game_missions SET status = 'archived'
     WHERE id = $1 AND status = 'draft'
     RETURNING id, external_id, version, title, district, status, definition_json,
               content_hash, published_at, created_by, updated_at`,
    [missionId]
  );
  if (!result.rows[0]) throw new Error("Apenas rascunhos podem ser arquivados sem substituir a versão publicada.");
  await audit(actorCentralUserId, "gaming_mission_archived", "Rascunho de missão arquivado.", { missionId, externalId: result.rows[0].external_id, version: result.rows[0].version });
  return toAdminVersion(result.rows[0]);
}

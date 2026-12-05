import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/db/client", () => ({
  isAcademyDatabaseConfigured: vi.fn(() => false),
  query: vi.fn(),
  transaction: vi.fn(),
}));
vi.mock("@/lib/repositories/academy-repository", () => ({ getSellerForSession: vi.fn() }));

import {
  applyGameMissionAction,
  createOrResumeGameSession,
  getGameSessionForSession,
  getGamingHubForSession,
  submitGamePracticeAnswer,
} from "@/features/mobimedical/gaming/gaming-repository";
import type { AcademySession } from "@/lib/auth/central-types";

function academySession(id: string): AcademySession {
  return {
    user: { id, email: `${id}@yatta.test`, name: id, role: "seller", status: "active" },
    access: {
      role: "seller",
      canManageUsers: false,
      canAccessAdmin: false,
      isRootAdmin: false,
      trainingTracks: ["mobimedical"],
      leadAccessPolicy: "standard",
      grant: { id: "yatta_academy", name: "YATTA Academy" },
    },
    token: `${id}-token`,
  };
}

async function completeConsultiveMission(session: AcademySession, attempt: string) {
  const gameSession = await createOrResumeGameSession(session, "cozinha-nao-pode-parar");
  let event = 0;
  for (const clueId of ["shift-board", "absence-notice", "night-shift-log", "operations-manager", "sst-material"]) {
    await applyGameMissionAction(session, gameSession.id, { type: "inspect", clueId }, `${attempt}-clue-${event++}`);
  }
  for (const actionId of ["ask-access", "ask-operation-impact", "ask-implication", "ask-need", "answer-nr1-safely", "invite-operations"]) {
    await applyGameMissionAction(session, gameSession.id, { type: "dialogue", actionId }, `${attempt}-dialogue-${event++}`);
  }
  return applyGameMissionAction(session, gameSession.id, { type: "complete" }, `${attempt}-complete`);
}

describe("Gaming repository memory adapter", () => {
  it("retoma a sessão em andamento e preserva o checkpoint", async () => {
    const session = academySession("resume-seller");
    const created = await createOrResumeGameSession(session, "cozinha-nao-pode-parar");
    await applyGameMissionAction(session, created.id, { type: "inspect", clueId: "shift-board" }, "resume-event-0001");
    const resumed = await createOrResumeGameSession(session, "cozinha-nao-pode-parar");

    expect(resumed.id).toBe(created.id);
    expect(resumed.state.discoveredClueIds).toContain("shift-board");
  });

  it("impede outro vendedor de ler a sessão", async () => {
    const owner = academySession("owner-seller");
    const intruder = academySession("intruder-seller");
    const created = await createOrResumeGameSession(owner, "cozinha-nao-pode-parar");

    await expect(getGameSessionForSession(intruder, created.id)).resolves.toBeNull();
  });

  it("devolve o mesmo resultado quando um evento é repetido", async () => {
    const session = academySession("idempotent-seller");
    const created = await createOrResumeGameSession(session, "cozinha-nao-pode-parar");
    const first = await applyGameMissionAction(session, created.id, { type: "inspect", clueId: "shift-board" }, "same-event-key-01");
    const duplicate = await applyGameMissionAction(session, created.id, { type: "inspect", clueId: "shift-board" }, "same-event-key-01");

    expect(duplicate).toEqual(first);
    expect(duplicate.session.state.discoveredClueIds).toEqual(["shift-board"]);
  });

  it("não permite farmar XP repetindo a mesma prática correta", async () => {
    const session = academySession("practice-seller");
    const first = await submitGamePracticeAnswer(session, "arena-nr1", "safe");
    const second = await submitGamePracticeAnswer(session, "arena-nr1", "safe");
    const hub = await getGamingHubForSession(session);

    expect(first.xpEarned).toBe(20);
    expect(second.xpEarned).toBe(0);
    expect(hub.totalXp).toBe(20);
  });

  it("expõe na sessão apenas o XP realmente concedido pela missão", async () => {
    const session = academySession("mission-xp-seller");
    const first = await completeConsultiveMission(session, "mission-first");
    const replay = await completeConsultiveMission(session, "mission-replay");

    expect(first.session.xpEarned).toBe(first.evaluation?.xpEarned);
    expect(replay.session.xpEarned).toBe(0);
  });
});

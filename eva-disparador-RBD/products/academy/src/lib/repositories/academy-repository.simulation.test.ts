import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/db/client", () => ({
  isAcademyDatabaseConfigured: vi.fn(() => true),
  query: vi.fn(),
  transaction: vi.fn(),
}));

import { query, transaction } from "@/lib/db/client";
import { saveSimulationEvaluationForStoredSession } from "@/lib/repositories/academy-repository";
import type { AcademySession } from "@/lib/auth/central-types";
import type { EvaluationReport } from "@/lib/types";

const mockedQuery = vi.mocked(query);
const mockedTransaction = vi.mocked(transaction);

const sellerRow = {
  id: "22222222-2222-4222-8222-222222222222",
  profile_id: "33333333-3333-4333-8333-333333333333",
  central_user_id: "central-seller",
  name: "Seller",
  email: "seller@yatta.test",
  role: "seller",
  score_total: 80,
  current_level: 2,
  compliance_status: "safe",
  approved: false,
  approved_at: null,
  approved_by: null,
  approved_reason: null,
  daily_lead_limit: 5,
  leads_assigned_today: 0,
  conversion_rate: 20,
  response_rate: 90,
  simulations_passed: 1,
  spin_simulation_passed: true,
  objection_simulation_passed: false,
  crm_completion_rate: 80,
  compliance_violations: 0,
  recurring_errors: [],
  certified_at: null,
  blocked_until: null,
};

const session: AcademySession = {
  user: { id: "central-seller", email: "seller@yatta.test", name: "Seller", role: "seller", status: "active" },
  access: {
    role: "seller",
    canAccessAdmin: false,
    canManageUsers: false,
    isRootAdmin: false,
    trainingTracks: [],
    leadAccessPolicy: "score_based",
    grant: { id: "yatta_academy", name: "YATTA Academy", accessLevel: "read" },
  },
  token: "token",
};

const report: EvaluationReport = {
  score_total: 88,
  aprovado: true,
  nivel: "B2B qualificado",
  scores: { produto: 18, preco: 14, compliance: 20, spin: 13, consultiva: 8, objecoes: 9, comunicacao: 4, crm: 2 },
  erros_graves: [],
  pontos_fortes: ["Boa condução"],
  pontos_a_melhorar: ["Aprofundar impacto"],
  feedback_para_o_vendedor: "Boa condução.",
  violacoes_compliance: [],
  liberacao_de_leads: { status: "liberado", tipo_de_lead: "B2B qualificado", limite_diario: 10 },
  proxima_acao: "Praticar objeções",
};

const completeTranscript = [
  { role: "assistant", parts: [{ type: "text", text: "Abertura oficial" }] },
  { role: "user", parts: [{ type: "text", text: "Pergunta diagnostica" }] },
  { role: "assistant", parts: [{ type: "text", text: "Resposta do cliente IA" }] },
];

describe("saveSimulationEvaluationForStoredSession", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockedQuery.mockResolvedValue({ rows: [sellerRow], rowCount: 1, command: "SELECT", oid: 0, fields: [] });
    mockedTransaction.mockImplementation(async (callback) => callback({ query: vi.fn() } as never));
  });

  it("rejects replaying an already evaluated simulation session", async () => {
    const client = {
      query: vi.fn()
        .mockResolvedValueOnce({ rows: [{ id: "session-1", transcript_json: completeTranscript, status: "in_progress" }] })
        .mockResolvedValueOnce({ rows: [{ id: "evaluation-1" }] }),
    };
    mockedTransaction.mockImplementation(async (callback) => callback(client as never));

    await expect(saveSimulationEvaluationForStoredSession(session, "session-1", report)).rejects.toThrow("ja avaliada");
    expect(client.query.mock.calls.some((call) => String(call[0]).includes("INSERT INTO simulation_evaluations"))).toBe(false);
  });

  it("requires the final AI client response before evaluation", async () => {
    const client = {
      query: vi.fn()
        .mockResolvedValueOnce({
          rows: [{
            id: "session-1",
            transcript_json: completeTranscript.slice(0, 2),
            status: "in_progress",
          }],
        })
        .mockResolvedValueOnce({ rows: [] }),
    };
    mockedTransaction.mockImplementation(async (callback) => callback(client as never));

    await expect(saveSimulationEvaluationForStoredSession(session, "session-1", report)).rejects.toThrow("resposta final");
    expect(client.query.mock.calls.some((call) => String(call[0]).includes("INSERT INTO simulation_evaluations"))).toBe(false);
  });
});

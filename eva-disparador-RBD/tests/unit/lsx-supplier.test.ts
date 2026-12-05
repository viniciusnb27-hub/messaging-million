import { describe, expect, it } from "vitest";
import {
  failureSourceLabel,
  failureText,
  livesStatusLabel,
  parseLsxSupplierStatus,
  ROUTINE_INFO,
  routineState,
  type LsxRoutine,
} from "@/lib/eva/lsx-supplier";

const routine = (patch: Partial<LsxRoutine>): LsxRoutine => ({
  key: "status_autoapply",
  flagKey: "eva.lsx_status_autoapply",
  enabled: true,
  flagUpdatedAt: null,
  lastRunAt: null,
  openFailures: 0,
  pending: 0,
  ...patch,
});

describe("LSX como fornecedor: leitura da RPC", () => {
  it("lê o JSON, ignora rotina desconhecida e nunca inventa dado", () => {
    const status = parseLsxSupplierStatus({
      empresaId: "e1",
      diretoria: true,
      routines: [
        { key: "patient_import", flagKey: "eva.clinic_lsx_import", enabled: false, pending: "2" },
        { key: "inventada", flagKey: "eva.x", enabled: true },
        { key: "profile_mirror" },
      ],
      lives: {
        byStatus: { PAGANTE: { eva: 3, lsxActive: 2, lsxInactive: 1 } },
        bound: 3,
        divergent: 1,
      },
      cost: {
        coveredLives: 13,
        tier: {
          tierCode: "UNDER_500",
          minLives: 0,
          maxLives: 499,
          costPerLifeCents: 690,
          effectiveFrom: "2026-10-16",
        },
        estimatedMonthlyCents: 8970,
      },
      failures: [{ source: "import", code: "lsx_unavailable", at: "2026-10-26T10:00:00Z" }],
    });
    expect(status.routines.map((r) => r.key)).toEqual(["patient_import"]);
    expect(status.routines[0]).toMatchObject({ enabled: false, pending: 2, lastRunAt: null });
    expect(status.lives.byStatus.PAGANTE).toEqual({
      eva: 3,
      lsxActive: 2,
      lsxInactive: 1,
      lsxUnknown: 0,
    });
    expect(status.cost.estimatedMonthlyCents).toBe(8970);
    expect(status.cost.tier?.maxLives).toBe(499);
    expect(status.reconciliation).toBeNull();
    expect(status.lastImport).toBeNull();
  });

  it("resposta vazia ou torta vira uma tela vazia, não um erro", () => {
    const status = parseLsxSupplierStatus(null);
    expect(status.routines).toEqual([]);
    expect(status.diretoria).toBe(false);
    expect(status.cost.tier).toBeNull();
    expect(status.cost.estimatedMonthlyCents).toBeNull();
    expect(status.failures).toEqual([]);
  });
});

describe("LSX como fornecedor: textos em português simples", () => {
  it("o estado da rotina diz o que importa", () => {
    expect(routineState(routine({ enabled: false })).label).toBe("Desligada");
    expect(routineState(routine({ key: "patient_import", enabled: false })).label).toBe(
      "Só simulação",
    );
    expect(routineState(routine({})).label).toBe("Ligada");
    expect(routineState(routine({ pending: 3 })).label).toBe("Ligada, com fila");
    expect(routineState(routine({ openFailures: 1, pending: 3 }))).toEqual({
      label: "Ligada, com falhas",
      tone: "danger",
    });
  });

  it("falhas viram frases, sem código técnico", () => {
    expect(failureText("lsx_unavailable")).toBe("A LSX está fora do ar ou instável");
    expect(failureText("sync_unknown")).toMatch(/tentar de novo/);
    expect(failureText("lsx_403_forbidden")).toBe("A LSX recusou o pedido");
    expect(failureText("qualquer_coisa_nova")).toBe("Falha sem descrição conhecida");
    expect(failureSourceLabel("mirror")).toBe("Espelho do cadastro");
    expect(failureSourceLabel("outra")).toBe("LSX");
  });

  it("usa os rótulos do status único e nenhuma rotina tem nome de variável", () => {
    expect(livesStatusLabel("DEGUSTACAO")).toBe("Degustação");
    expect(livesStatusLabel("CORTESIA")).toBe("Cortesia");
    expect(livesStatusLabel("SEM_STATUS")).toBe("Sem status");
    for (const info of Object.values(ROUTINE_INFO)) {
      expect(`${info.title} ${info.description}`).not.toMatch(/eva\.|_ENABLED|flag|worker|dry/i);
    }
  });
});

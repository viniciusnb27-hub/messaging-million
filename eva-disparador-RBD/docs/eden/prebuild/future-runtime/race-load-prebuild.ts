// PREBUILD ONLY — candidate directed concurrency/load scenarios. No external effects.

export interface EvaRaceScenario {
  id: string;
  concurrency: number;
  expectedSingleEffect?: boolean;
  expectedNoDoubleSpend?: boolean;
  expectedNoCrossTenantWidening?: boolean;
  expectedCycleBlocked?: boolean;
}

export const EVA_RACE_LOAD_SCENARIOS: EvaRaceScenario[] = [
  { id: "lead_create_100", concurrency: 100, expectedSingleEffect: true },
  { id: "dispatch_retry_100", concurrency: 100, expectedSingleEffect: true },
  { id: "fake_withdrawal_100", concurrency: 100, expectedNoDoubleSpend: true },
  { id: "cross_tenant_parallel_100", concurrency: 100, expectedNoCrossTenantWidening: true },
  { id: "agent_cycle_a_b_a", concurrency: 1, expectedCycleBlocked: true },
];

export interface EvaLoadGateResult {
  scenarioId: string;
  passed: boolean;
  observedOperations: number;
  committedEffects: number;
  duplicateEffects: number;
  reasonCode?: string;
}

export function assertSingleCommittedEffect(result: EvaLoadGateResult): void {
  if (result.committedEffects !== 1 || result.duplicateEffects !== 0) {
    throw new Error(`RACE_GATE_FAILED:${result.scenarioId}`);
  }
}

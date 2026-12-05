import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  type AsaasInboxWorkerHandlerDependencies,
  createAsaasInboxWorkerHandler,
} from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";
import { processProductSubscriptionInboxFromEnvironment } from "../../supabase/functions/_shared/product-subscription-inbox-worker.ts";

/**
 * The asaas-payment-inbox-worker also processes MobiMedical's real PIX. With
 * EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION absent (production on deploy), the
 * new MobiPedidos step must leave every MobiMedical run identical: HTTP
 * status, exact response bytes, failure logs and the order of the steps; and
 * it must not call the database for the MobiPedidos step at all. The database
 * side (same inbox, same events, with and without the step) is in pgTAP
 * eva_product_checkout_mobimedical_inbox_parity.
 */

const MOBIMEDICAL = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const MOBIPEDIDOS_PRODUCT = "11111111-2222-4333-8444-555555555555";
const VALID_AUTHORIZATION = JSON.stringify({
  empresaId: MOBIMEDICAL,
  productId: MOBIPEDIDOS_PRODUCT,
  accountRef: "acc-eva",
  enabled: true,
});

type Scenario = {
  name: string;
  deps: () => Omit<AsaasInboxWorkerHandlerDependencies, "authorize" | "productSteps">;
};

const financial = { claimed: 3, processed: 2, held: 1, externalEffects: false as const };
const clinical = {
  claimed: 1,
  verified: 1,
  unknown: 0,
  superseded: 0,
  externalEffects: true,
  consultationHistory: {
    checked: 2,
    finished: 1,
    canceled: 0,
    open: 1,
    unknown: 0,
    externalEffects: false as const,
  },
};

// Representative MobiMedical runs, including the failure paths.
const scenarios: Scenario[] = [
  {
    name: "PIX received, posted, LSX synced",
    deps: () => ({
      reconcile: async () =>
        ({ mode: "observe", externalEffects: false, checked: 4 }) as unknown as never,
      process: async () => financial,
      contractSteps: async () =>
        ({ issued: 0, cancelled: 1, externalEffects: true }) as unknown as never,
      installmentEvents: async () => ({
        enabled: true,
        checked: 1,
        outcomes: { marked_overdue: 1 },
        externalEffects: false,
      }),
      dunning: async () => ({ enabled: false, externalEffects: false }) as unknown as never,
      afterProcess: async () => clinical,
    }),
  },
  {
    name: "only canonical posting (every optional step off)",
    deps: () => ({ process: async () => financial }),
  },
  {
    name: "contract step failing",
    deps: () => ({
      process: async () => financial,
      contractSteps: async () => {
        throw new Error("contract_down");
      },
      afterProcess: async () => clinical,
    }),
  },
  {
    name: "installment and dunning steps failing",
    deps: () => ({
      process: async () => financial,
      installmentEvents: async () => {
        throw new Error("installments_down");
      },
      dunning: async () => {
        throw new Error("dunning_down");
      },
    }),
  },
  {
    name: "reconciliation failing",
    deps: () => ({
      reconcile: async () => {
        throw new Error("asaas_down");
      },
      process: async () => financial,
    }),
  },
  {
    name: "clinic sync off by a bad setting",
    deps: () => ({
      process: async () => financial,
      afterProcess: async () => ({
        claimed: 0,
        verified: 0,
        unknown: 0,
        superseded: 0,
        externalEffects: false,
        configError: "clinic_sync_config_invalid",
      }),
    }),
  },
  {
    name: "LSX outcome unknown",
    deps: () => ({
      process: async () => financial,
      afterProcess: async () => ({ ...clinical, unknown: 1 }),
    }),
  },
  {
    name: "canonical posting failing (503)",
    deps: () => ({
      process: async () => {
        throw new Error("asaas_inbox_worker_unavailable");
      },
    }),
  },
  {
    name: "clinic sync failing (503)",
    deps: () => ({
      process: async () => financial,
      afterProcess: async () => {
        throw new Error("lsx_down");
      },
    }),
  },
];

/** Wraps every dependency to record the order in which the handler calls them. */
function traced(
  base: Omit<AsaasInboxWorkerHandlerDependencies, "authorize" | "productSteps">,
  order: string[],
) {
  const wrapped: Record<string, unknown> = {};
  for (const [name, fn] of Object.entries(base)) {
    wrapped[name] = async () => {
      order.push(name);
      return await (fn as () => Promise<unknown>)();
    };
  }
  return wrapped as Omit<AsaasInboxWorkerHandlerDependencies, "authorize" | "productSteps">;
}

let logs: string[];

beforeEach(() => {
  logs = [];
  for (const level of ["log", "info", "warn", "error"] as const)
    vi.spyOn(console, level).mockImplementation((...args: unknown[]) => {
      logs.push(`${level}:${args.map((value) => String(value)).join(" ")}`);
    });
});

afterEach(() => {
  vi.restoreAllMocks();
});

async function run(
  scenario: Scenario,
  productSteps?: AsaasInboxWorkerHandlerDependencies["productSteps"],
) {
  logs.length = 0;
  const order: string[] = [];
  const deps = traced(scenario.deps(), order);
  const handler = createAsaasInboxWorkerHandler({
    authorize: () => true,
    ...deps,
    ...(productSteps
      ? {
          productSteps: async () => {
            order.push("productSteps");
            return await productSteps();
          },
        }
      : {}),
  });
  const response = await handler(new Request("https://unit.invalid/", { method: "POST" }));
  return {
    status: response.status,
    body: await response.text(),
    // The MobiPedidos step itself is not a MobiMedical step.
    order: order.filter((name) => name !== "productSteps"),
    logs: [...logs],
  };
}

describe("asaas-payment-inbox-worker: MobiMedical runs are unchanged without the MobiPedidos env", () => {
  it.each(scenarios.map((scenario) => [scenario.name, scenario] as const))(
    "%s: identical status, bytes, logs and step order; no MobiPedidos RPC",
    async (_name, scenario) => {
      const baseline = await run(scenario);
      // The log comparison is not vacuous: failing runs do log (a failed
      // reconciliation is only reported in the receipt, as on main).
      if (/step failing|steps failing|\(503\)|unknown|bad setting/.test(scenario.name))
        expect(baseline.logs.length).toBeGreaterThan(0);
      for (const absent of [undefined, ""]) {
        const rpc = vi.fn();
        const resolveConnection = vi.fn(() => ({ empresaId: MOBIMEDICAL, accountRef: "acc-eva" }));
        const withStep = await run(
          scenario,
          async () =>
            await processProductSubscriptionInboxFromEnvironment(
              { rpc },
              absent,
              resolveConnection,
            ),
        );
        expect(withStep).toEqual(baseline);
        expect(withStep.body).not.toContain("productSubscriptions");
        expect(rpc).not.toHaveBeenCalled();
        expect(resolveConnection).not.toHaveBeenCalled();
      }
    },
  );

  it.each(scenarios.slice(0, 7).map((scenario) => [scenario.name, scenario] as const))(
    "%s: with the env set, MobiMedical fields keep their values and order; the product receipt is only appended",
    async (_name, scenario) => {
      const baseline = await run(scenario);
      const receipt = { claimed: 1, recorded: 1, held: 0, applied: 1, externalEffects: false };
      const rpc = vi.fn().mockResolvedValue({ data: receipt, error: null });
      const withStep = await run(
        scenario,
        async () =>
          await processProductSubscriptionInboxFromEnvironment(
            { rpc },
            VALID_AUTHORIZATION,
            () => ({
              empresaId: MOBIMEDICAL,
              accountRef: "acc-eva",
            }),
          ),
      );
      expect(withStep.status).toBe(baseline.status);
      expect(withStep.order).toEqual(baseline.order);
      expect(withStep.logs).toEqual(baseline.logs);
      const body = JSON.parse(withStep.body) as Record<string, unknown>;
      const { productSubscriptions, ...mobimedical } = body;
      expect(productSubscriptions).toEqual(receipt);
      expect(JSON.stringify(mobimedical)).toBe(baseline.body);
      expect(Object.keys(body).at(-1)).toBe("productSubscriptions");
      expect(rpc).toHaveBeenCalledTimes(1);
      expect(rpc).toHaveBeenCalledWith("eva_product_subscription_inbox_process", {
        p_empresa_id: MOBIMEDICAL,
        p_product_id: MOBIPEDIDOS_PRODUCT,
        p_account_ref: "acc-eva",
        p_limit: 25,
      });
    },
  );

  it("a malformed MobiPedidos env never turns a MobiMedical run into a 503 nor changes its fields", async () => {
    const scenario = scenarios[0];
    const baseline = await run(scenario);
    const rpc = vi.fn();
    const withStep = await run(
      scenario,
      async () =>
        await processProductSubscriptionInboxFromEnvironment({ rpc }, "{not json", () => ({
          empresaId: MOBIMEDICAL,
          accountRef: "acc-eva",
        })),
    );
    expect(withStep.status).toBe(200);
    expect(withStep.order).toEqual(baseline.order);
    const { productSubscriptions, ...mobimedical } = JSON.parse(withStep.body) as Record<
      string,
      unknown
    >;
    expect(productSubscriptions).toEqual({
      error: "product_subscription_steps_unavailable",
      externalEffects: false,
    });
    expect(JSON.stringify(mobimedical)).toBe(baseline.body);
    expect(rpc).not.toHaveBeenCalled();
    // Only a stable code is logged, never the env value.
    expect(withStep.logs.join("\n")).not.toContain("{not json");
  });

  it("runs after the contract steps and before the installment step", async () => {
    const order: string[] = [];
    const step = (name: string, value: unknown) => async () => {
      order.push(name);
      return value as never;
    };
    await createAsaasInboxWorkerHandler({
      authorize: () => true,
      reconcile: step("reconcile", { externalEffects: false }),
      process: step("process", financial),
      contractSteps: step("contract", { externalEffects: false }),
      productSteps: step("product", null),
      installmentEvents: step("installments", { enabled: false, externalEffects: false }),
      dunning: step("dunning", { enabled: false, externalEffects: false }),
      afterProcess: step("clinic", clinical),
    })(new Request("https://unit.invalid/", { method: "POST" }));
    expect(order).toEqual([
      "reconcile",
      "process",
      "contract",
      "product",
      "installments",
      "dunning",
      "clinic",
    ]);
  });

  it("the worker Edge reads the MobiPedidos scope only from the server env and changes no other step", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
      "utf8",
    );
    expect(source.match(/EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION/g)).toHaveLength(1);
    expect(source.match(/productSteps:/g)).toHaveLength(1);
    // The MobiMedical scopes and permits stay as they were.
    expect(source).toContain('Deno.env.get("EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION")');
    expect(source).toContain("...MOBIMEDICAL_ASAAS_INBOX_SCOPE");
  });
});

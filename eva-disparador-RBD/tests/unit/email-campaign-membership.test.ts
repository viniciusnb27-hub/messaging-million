import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, vi } from "vitest";

let source: string;
beforeAll(async () => {
  const file = await readFile(
    resolve(process.cwd(), "supabase/functions/email-campaigns/index.ts"),
    "utf8",
  );
  const start = file.indexOf("function requireValue(");
  if (start < 0) throw new Error("email helper boundary missing");
  source = ts.transpileModule(file.slice(start), {
    compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 },
  }).outputText;
});

function fixture(
  action: string,
  membership: "active" | "inactive" | "absent" | "other-company" | "error",
  owner = true,
  importDenied = false,
) {
  const writes = vi.fn();
  const rpc = vi.fn(async (name: string) =>
    name === "eva_import_email_campaign_recipients"
      ? {
          data: importDenied ? null : { inserted: 1 },
          error: importDenied ? { status: 404, code: "not_found" } : null,
        }
      : { data: {}, error: null },
  );
  const campaign = {
    id: "campaign-a",
    empresa_id: "company-a",
    user_id: "owner-a",
    category: "transactional",
  };
  const queries: Array<{ table: string; filters: Record<string, unknown> }> = [];
  const service = {
    rpc,
    from(table: string) {
      const filters: Record<string, unknown> = {};
      queries.push({ table, filters });
      const query = {
        select: () => query,
        eq: (key: string, value: unknown) => {
          filters[key] = value;
          return query;
        },
        maybeSingle: async () => {
          if (table === "email_campaigns") {
            return {
              data: owner && filters.user_id === campaign.user_id ? campaign : null,
              error: null,
            };
          }
          if (table !== "crm_empresa_members") throw new Error(`Unexpected query: ${table}`);
          const row =
            membership === "absent"
              ? null
              : {
                  empresa_id: membership === "other-company" ? "company-b" : "company-a",
                  user_id: "owner-a",
                  active: membership !== "inactive",
                };
          const matches =
            row &&
            Object.entries(filters).every(([key, value]) => row[key as keyof typeof row] === value);
          return {
            data: matches ? { user_id: row.user_id } : null,
            error: membership === "error" ? new Error("synthetic") : null,
          };
        },
        upsert: (...args: unknown[]) => {
          writes(table, ...args);
          return query;
        },
        insert: (...args: unknown[]) => {
          writes(table, ...args);
          return query;
        },
        update: (...args: unknown[]) => {
          writes(table, ...args);
          return query;
        },
      };
      return query;
    },
  };
  class HttpError extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  }
  let handler!: (request: Request) => Promise<{ status: number; code?: string }>;
  vm.runInNewContext(source, {
    serve: (fn: typeof handler) => {
      handler = fn;
    },
    HttpError,
    handlePreflight: () => null,
    requirePost: () => undefined,
    requireUser: async () => ({ id: "owner-a" }),
    readValidatedJson: async () => ({
      action,
      campaign_id: campaign.id,
      control_action: "pause",
      contacts: [{ email: "fixture@example.invalid" }],
    }),
    inputSchema: {},
    createServiceClient: () => service,
    createUserClient: () => ({ rpc }),
    consumeUserRateLimit: async () => undefined,
    normalizeEmail: (email: string) => email,
    deriveBrazilianGeography: () => ({ ddd: null, state: null, macroRegion: null }),
    logEvent: () => undefined,
    errorResponse: (_request: unknown, error: HttpError) => ({
      status: error.status,
      code: error.code,
    }),
    jsonResponse: (_request: unknown, status: number) => ({ status }),
  });
  return { run: () => handler({} as Request), writes, rpc, queries };
}

describe("email campaign active membership boundary", () => {
  for (const action of ["import_recipients", "start_campaign", "control_campaign", "send_test"]) {
    for (const membership of ["inactive", "absent", "other-company", "error"] as const) {
      it(`${action} rejects ${membership} before service writes or enqueue`, async () => {
        const f = fixture(action, membership);
        expect(await f.run()).toMatchObject({ status: membership === "error" ? 503 : 404 });
        expect(f.writes).not.toHaveBeenCalled();
        expect(f.rpc).not.toHaveBeenCalled();
        expect(f.queries[1]).toEqual({
          table: "crm_empresa_members",
          filters: { empresa_id: "company-a", user_id: "owner-a", active: true },
        });
      });
    }
  }
  for (const action of ["start_campaign", "control_campaign"]) {
    it(`${action} preserves the active owner RPC`, async () => {
      const f = fixture(action, "active");
      expect(await f.run()).toMatchObject({ status: 200 });
      expect(f.rpc).toHaveBeenCalledOnce();
      expect(f.rpc).toHaveBeenCalledWith(
        action === "start_campaign" ? "start_email_campaign" : "control_email_campaign",
        action === "start_campaign"
          ? { p_campaign_id: "campaign-a" }
          : { p_campaign_id: "campaign-a", p_action: "pause" },
      );
    });
  }
  it("does not grant a non-owner access merely because membership exists", async () => {
    const f = fixture("start_campaign", "active", false);
    expect(await f.run()).toMatchObject({ status: 404 });
    expect(f.queries).toHaveLength(1);
    expect(f.rpc).not.toHaveBeenCalled();
  });
  it("preserves recipient import for an active owner", async () => {
    const f = fixture("import_recipients", "active");
    expect(await f.run()).toMatchObject({ status: 201 });
    expect(f.writes).not.toHaveBeenCalled();
    expect(f.rpc).toHaveBeenCalledWith(
      "eva_import_email_campaign_recipients",
      expect.objectContaining({
        p_campaign_id: "campaign-a",
        p_user_id: "owner-a",
        p_rows: [
          expect.objectContaining({ campaign_id: "campaign-a", email: "fixture@example.invalid" }),
        ],
      }),
    );
    expect(f.queries.map((query) => query.table)).toEqual([
      "email_campaigns",
      "crm_empresa_members",
    ]);
  });
  it("does not fall back to privileged upserts when membership is revoked after the Edge lookup", async () => {
    const f = fixture("import_recipients", "active", true, true);
    expect(await f.run()).toMatchObject({ status: 404 });
    expect(f.rpc).toHaveBeenCalledOnce();
    expect(f.writes).not.toHaveBeenCalled();
  });
});

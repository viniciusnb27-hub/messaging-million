import { describe, expect, it } from "vitest";
import { gestorBucket, gestorFunction, gestorFunctionUrl } from "./edge-functions";

describe("nomes do Gestor no projeto do EVA", () => {
  it("prefixa as Edge Functions com gestor-", () => {
    expect(gestorFunction("asset-operations")).toBe("gestor-asset-operations");
    expect(gestorFunctionUrl("https://projeto.supabase.co///", "asaas-webhook")).toBe(
      "https://projeto.supabase.co/functions/v1/gestor-asaas-webhook",
    );
  });

  it("prefixa os buckets com gestor-", () => {
    expect(gestorBucket("vehicle-photos")).toBe("gestor-vehicle-photos");
  });
});

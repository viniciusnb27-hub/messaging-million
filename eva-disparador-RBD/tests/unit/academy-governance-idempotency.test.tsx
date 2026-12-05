import React, { type PropsWithChildren } from "react";
import { readFileSync } from "node:fs";
import { act, cleanup, renderHook } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { useEvaAcademy } from "@/lib/eva/academy";

const { invokeRpc } = vi.hoisted(() => ({ invokeRpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: invokeRpc } }));

const migration = readFileSync(
  "supabase/migrations/20261015060300_eva_academy_scoped_content_governance.sql",
  "utf8",
);

describe("Academy human review and idempotency contracts", () => {
  let client: QueryClient;

  beforeEach(() => {
    invokeRpc.mockReset();
    invokeRpc.mockResolvedValue({ data: { status: "PUBLISHED" }, error: null });
    client = new QueryClient({
      defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
    });
  });

  afterEach(() => {
    cleanup();
    client.clear();
  });

  function wrapper({ children }: PropsWithChildren) {
    return <QueryClientProvider client={client}>{children}</QueryClientProvider>;
  }

  it("calls the canonical assigned-scope helper with its three-UUID signature", () => {
    const calls = [
      ...migration.matchAll(/private\.eva_business_unit_has_assigned_scope\(([^)]*)\)/gs),
    ];
    expect(calls.length).toBeGreaterThan(0);
    expect(calls.map(([, args]) => args.split(",").map((arg) => arg.trim()))).toEqual(
      expect.arrayContaining([
        ["v_empresa", "v_actor", "p_business_unit_id"],
        ["v_empresa", "v_actor", "v_course.business_unit_id"],
        ["v_course.empresa_id", "v_actor", "v_course.business_unit_id"],
      ]),
    );
    expect(calls.every(([, args]) => args.split(",").length === 3)).toBe(true);
  });

  it("sends stable caller-provided keys to content review and certification RPCs", async () => {
    const { result } = renderHook(() => useEvaAcademy("company", "reviewer"), { wrapper });
    await act(async () => {
      await result.current.reviewContent.mutateAsync({
        revisionId: "revision",
        decision: "PUBLISH",
        reason: "Independent review",
        idempotencyKey: "review-key",
      });
      await result.current.certify.mutateAsync({
        enrollmentId: "enrollment",
        idempotencyKey: "cert-key",
      });
    });

    expect(invokeRpc).toHaveBeenCalledWith("eva_academy_content_review", {
      p_revision_id: "revision",
      p_decision: "PUBLISH",
      p_reason: "Independent review",
      p_idempotency_key: "review-key",
    });
    expect(invokeRpc).toHaveBeenCalledWith("eva_academy_issue_certification", {
      p_enrollment_id: "enrollment",
      p_idempotency_key: "cert-key",
    });
  });

  it("requires Academy product entitlement for product-scoped learning and exposes only manageable products", async () => {
    expect(migration).toContain("product.status='active' and product.academy_enabled");
    expect(migration).toContain("access_row.access_status='enabled'");
    expect(migration).toContain("access_row.can_open");
    expect(migration).toContain("access_row.product_id=product.id");
    expect(migration).toContain("'products',v_products");
    expect(migration).toContain("'product_id',course.product_id");
    const certification = migration.slice(
      migration.indexOf("create function public.eva_academy_issue_certification"),
      migration.indexOf("drop function if exists public.eva_academy_content_review"),
    );
    expect(certification).toContain("Academy certification scope denied");
    expect(certification).toContain("v_course.product_id");

    const { result } = renderHook(() => useEvaAcademy("company", "reviewer"), { wrapper });
    await act(async () => {
      await result.current.proposeCourse.mutateAsync({
        empresaId: "company",
        courseKey: "mobi-academy",
        title: "MobiMedical",
        description: null,
        productId: "mobimedical-product",
        businessUnitId: null,
        passScoreBps: 7000,
        grantsCapability: null,
        idempotencyKey: "course-product-key",
      });
    });
    expect(invokeRpc).toHaveBeenCalledWith(
      "eva_academy_course_propose",
      expect.objectContaining({
        p_product_id: "mobimedical-product",
        p_idempotency_key: "course-product-key",
      }),
    );
  });

  it("requires an independent reviewer and replays review results before the DRAFT gate", () => {
    expect(migration).toContain("v_revision.created_by=v_actor");
    expect(migration).toContain("Academy author cannot approve or reject their own revision");
    expect(migration).toContain(
      "'academy.content.review','PEOPLE','ACADEMY_CONTENT_REVISION','CUSTOM','academy.content.publish','HIGH',true,false",
    );
    const review = migration.slice(
      migration.indexOf("create function public.eva_academy_content_review"),
      migration.indexOf("revoke all on function public.eva_academy_course_propose"),
    );
    expect(review.indexOf("private.eva_academy_command_replay")).toBeGreaterThan(-1);
    expect(review.indexOf("private.eva_academy_command_replay")).toBeLessThan(
      review.indexOf("v_revision.status<>'DRAFT'"),
    );
    expect(review).toContain("'requestHash',v_hash");
    expect(migration).toContain("actor_user_id,approved_by,approved_at");
    expect(migration).toContain("then (p_payload->>'maker')::uuid else p_actor_user_id end");
    expect(migration).toContain("'reviewerUserId',p_actor_user_id");
  });

  it("records certification through one replayable command/event handler", () => {
    const certification = migration.slice(
      migration.indexOf("create function public.eva_academy_issue_certification"),
      migration.indexOf("drop function if exists public.eva_academy_content_review"),
    );
    expect(certification).toContain("p_idempotency_key text");
    expect(certification).toContain("private.eva_academy_command_replay");
    expect(certification).toContain("private.eva_academy_record_command");
    expect(certification).not.toContain("insert into public.eva_event_ledger");
    expect(migration).toContain(
      "drop function if exists public.eva_academy_issue_certification(uuid)",
    );
  });
});

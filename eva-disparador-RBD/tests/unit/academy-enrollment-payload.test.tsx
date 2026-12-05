import React, { type PropsWithChildren } from "react";
import { act, cleanup, renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { useEvaAcademy } from "@/lib/eva/academy";

const { invokeRpc } = vi.hoisted(() => ({ invokeRpc: vi.fn() }));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: invokeRpc },
}));

describe("Academy self-enrollment", () => {
  let client: QueryClient;

  beforeEach(() => {
    invokeRpc.mockReset();
    invokeRpc.mockResolvedValue({ data: {}, error: null });
    client = new QueryClient({
      defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
    });
  });

  afterEach(() => {
    cleanup();
    client.clear();
    vi.restoreAllMocks();
  });

  function wrapper({ children }: PropsWithChildren) {
    return <QueryClientProvider client={client}>{children}</QueryClientProvider>;
  }

  it("uses the authenticated learner and an idempotency key, then refreshes the company snapshot", async () => {
    const invalidate = vi.spyOn(client, "invalidateQueries");
    const { result } = renderHook(() => useEvaAcademy("company-a", "student-a"), { wrapper });

    await act(async () => {
      await result.current.enroll.mutateAsync({ courseId: "course-a", idempotencyKey: "retry-1" });
    });

    expect(invokeRpc).toHaveBeenCalledWith("eva_academy_enroll", {
      p_course_id: "course-a",
      p_user_id: "student-a",
      p_idempotency_key: "retry-1",
    });
    const enrollmentCall = invokeRpc.mock.calls.find(([name]) => name === "eva_academy_enroll");
    expect(enrollmentCall?.[1]).toHaveProperty("p_idempotency_key", "retry-1");
    expect(invalidate).toHaveBeenCalledWith({
      queryKey: ["eva-academy", "student-a", "company-a", []],
    });
  });

  it("propagates enrollment rejection without invalidating a successful snapshot", async () => {
    invokeRpc.mockImplementation(async (name: string) =>
      name === "eva_academy_enroll"
        ? { data: null, error: { message: "Course unavailable" } }
        : { data: {}, error: null },
    );
    const invalidate = vi.spyOn(client, "invalidateQueries");
    const { result } = renderHook(() => useEvaAcademy("company-a", "student-a"), { wrapper });

    await act(async () => {
      await expect(
        result.current.enroll.mutateAsync({ courseId: "course-a", idempotencyKey: "retry-1" }),
      ).rejects.toThrow("Course unavailable");
    });

    expect(invalidate).not.toHaveBeenCalled();
  });

  it("does not reuse one learner's snapshot when the account changes in the same company", async () => {
    let resolveSecond!: (value: { data: unknown; error: null }) => void;
    const secondSnapshot = new Promise<{ data: unknown; error: null }>((resolve) => {
      resolveSecond = resolve;
    });
    invokeRpc.mockImplementation(async (name: string) => {
      if (name !== "eva_academy_snapshot") return { data: {}, error: null };
      if (invokeRpc.mock.calls.filter(([callName]) => callName === name).length === 1) {
        return {
          data: {
            enrollments: [{ id: "enrollment-a", user_id: "student-a" }],
          },
          error: null,
        };
      }
      return secondSnapshot;
    });

    const { result, rerender } = renderHook(
      ({ userId }: { userId: string }) => useEvaAcademy("company-a", userId),
      { initialProps: { userId: "student-a" }, wrapper },
    );
    await waitFor(() =>
      expect(result.current.query.data).toEqual({
        enrollments: [{ id: "enrollment-a", user_id: "student-a" }],
      }),
    );

    rerender({ userId: "student-b" });
    expect(result.current.query.data).toBeUndefined();

    resolveSecond({
      data: { enrollments: [{ id: "enrollment-b", user_id: "student-b" }] },
      error: null,
    });
    await waitFor(() =>
      expect(result.current.query.data).toEqual({
        enrollments: [{ id: "enrollment-b", user_id: "student-b" }],
      }),
    );
  });
});

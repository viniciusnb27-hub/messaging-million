import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import LeadVaultPage from "@/pages/LeadVaultPage";
import { mockLeadDataClient } from "@/lib/eva/lead-vault/mock-client";
import type {
  LeadDataClient,
  LeadVaultOverview,
  LeadVaultSegmentResult,
} from "@/lib/eva/lead-vault/types";
import { DEFAULT_LEAD_VAULT_FILTERS } from "@/lib/eva/lead-vault/types";

const toast = vi.hoisted(() => ({ success: vi.fn(), info: vi.fn() }));
vi.mock("sonner", () => ({ toast }));
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((ok, fail) => {
    resolve = ok;
    reject = fail;
  });
  return { promise, resolve, reject };
}

function client(source: string): LeadDataClient {
  return {
    getOverview: async () => ({ ...(await mockLeadDataClient.getOverview()), sourceLabel: source }),
    previewSegment: (filters) => mockLeadDataClient.previewSegment(filters),
    exactCount: (filters) => mockLeadDataClient.exactCount(filters),
    getSample: (filters) => mockLeadDataClient.getSample(filters),
  };
}

describe("Lead Vault obsolete reads", () => {
  it.each([false, true])(
    "ignores old initial response after client swap (reject=%s)",
    async (reject) => {
      const old = deferred<LeadVaultOverview>();
      const a = { ...client("Fonte A"), getOverview: () => old.promise };
      const b = client("Fonte B");
      const view = render(<LeadVaultPage client={a} />);
      view.rerender(<LeadVaultPage client={b} />);
      await screen.findByText("Fonte B");
      await act(async () => {
        if (reject) old.reject(new Error("OLD_ERROR"));
        else old.resolve({ ...(await mockLeadDataClient.getOverview()), sourceLabel: "Fonte A" });
      });
      expect(screen.getByText("Fonte B")).toBeInTheDocument();
      expect(screen.queryByText("Fonte A")).not.toBeInTheDocument();
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    },
  );

  it.each([
    ["preset", false],
    ["exact", false],
    ["preset", true],
    ["exact", true],
  ] as const)(
    "ignores obsolete %s settlement (reject=%s) and leaves the new client loading",
    async (operation, reject) => {
      const pending = deferred<LeadVaultSegmentResult>();
      const next = deferred<LeadVaultOverview>();
      const a = client("Fonte A");
      if (operation === "exact") a.exactCount = () => pending.promise;
      else
        a.previewSegment = vi
          .fn()
          .mockImplementationOnce((filters) => mockLeadDataClient.previewSegment(filters))
          .mockImplementation(() => pending.promise);
      const view = render(<LeadVaultPage client={a} />);
      await screen.findByText("Fonte A");
      fireEvent.click(
        screen.getByRole("button", {
          name: operation === "exact" ? "Calcular público exato" : "Restaurantes iFood",
        }),
      );
      view.rerender(
        <LeadVaultPage client={{ ...client("Fonte B"), getOverview: () => next.promise }} />,
      );
      await act(async () => {
        if (reject) pending.reject(new Error("OLD_ERROR"));
        else pending.resolve(await mockLeadDataClient.previewSegment(DEFAULT_LEAD_VAULT_FILTERS));
      });
      expect(screen.getByText("Carregando Lead Vault…")).toBeInTheDocument();
      expect(screen.queryByText("Fonte A")).not.toBeInTheDocument();
      expect(toast.success).not.toHaveBeenCalled();
      await act(async () =>
        next.resolve({ ...(await mockLeadDataClient.getOverview()), sourceLabel: "Fonte B" }),
      );
      expect(await screen.findByText("Fonte B")).toBeInTheDocument();
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    },
  );
});

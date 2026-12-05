import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ClientPaymentSnapshot, useClientPaymentPortal } from "@/lib/eva/clinic-client";

const m = vi.hoisted(() => ({ resume: vi.fn(), refuse: false }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { auth: {} } }));
vi.mock("@/lib/patient-plan-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/patient-plan-client")>()),
  usePatientPlanResume: () => ({
    mutateAsync: (contractId: string) =>
      m.refuse ? Promise.reject(new Error("resume_failed")) : m.resume(contractId),
    isPending: false,
  }),
}));

import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import {
  matchPendingPlanContract,
  PatientPaymentsPanel,
} from "@/components/patient/PatientAccountPanels";
import { safePatientPix } from "@/lib/patient-plan-client";

function crc16(value: string) {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}
const body =
  "00020126580014br.gov.bcb.pix0136123e4567-e12b-12d1-a456-4266554400005204000053039865802BR5913Pessoa Sintet6009SAO PAULO62070503***6304";
const pix = {
  qrCodeBase64: btoa(String.fromCharCode(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0)).concat(
    "A".repeat(120),
  ),
  copyPaste: `${body}${crc16(body)}`,
  // Far future: the component hides an expired QR code.
  expiresAt: "2099-12-31T23:59:59-03:00",
};
const invoiceUrl = "https://www.asaas.com/i/synthetic";
const contractId = "4a1baa53-b9f6-45e3-af4e-109ac8562ceb";
const openItem: ClientPaymentSnapshot["open"][number] = {
  installmentNumber: 1,
  dueDate: "2026-10-22",
  amountCents: 3990,
  status: "pending",
  paymentUrl: null,
  reusedExistingCharge: false,
};

function renderPanel(pending = [{ contractId, amountCents: 3990, dueDate: "2026-10-22" }]) {
  const data: ClientPaymentSnapshot = {
    snapshotClass: "EVA_CLIENT_PAYMENTS",
    empresaId: "company",
    productId: "product",
    open: [openItem],
    paid: [],
    externalEffects: false,
    generatedAt: "2026-10-23T12:00:00.000Z",
  };
  render(
    <PatientPaymentsPanel
      pendingPlanContracts={pending}
      payments={
        {
          data,
          error: null,
          isLoading: false,
          isFetching: false,
          refetch: vi.fn(),
        } as unknown as ReturnType<typeof useClientPaymentPortal>
      }
    />,
  );
}

beforeEach(() => {
  m.resume.mockReset();
  m.refuse = false;
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe("PIX on the portal", () => {
  it("shows the QR code, the copia e cola and keeps the invoice as alternative", () => {
    render(<PatientPixPayment pix={pix} paymentUrl={invoiceUrl} />);
    expect(screen.getByRole("img", { name: "QR code do PIX" }).getAttribute("src")).toBe(
      `data:image/png;base64,${pix.qrCodeBase64}`,
    );
    expect((screen.getByLabelText("PIX copia e cola") as HTMLTextAreaElement).value).toBe(
      pix.copyPaste,
    );
    expect(screen.getByRole("link", { name: "Abrir fatura" }).getAttribute("href")).toBe(
      invoiceUrl,
    );
  });

  it("copies the code with the clipboard", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    vi.stubGlobal("navigator", { ...navigator, clipboard: { writeText } });
    render(<PatientPixPayment pix={pix} paymentUrl={invoiceUrl} />);
    fireEvent.click(screen.getByRole("button", { name: "Copiar código PIX" }));
    await screen.findByRole("button", { name: "Código copiado" });
    expect(writeText).toHaveBeenCalledWith(pix.copyPaste);
  });

  it("selects the code when the clipboard is refused", async () => {
    vi.stubGlobal("navigator", {
      ...navigator,
      clipboard: { writeText: vi.fn().mockRejectedValue(new Error("denied")) },
    });
    render(<PatientPixPayment pix={pix} paymentUrl={invoiceUrl} />);
    fireEvent.click(screen.getByRole("button", { name: "Copiar código PIX" }));
    await screen.findByText(/O código está selecionado/);
    const field = screen.getByLabelText("PIX copia e cola") as HTMLTextAreaElement;
    expect(document.activeElement).toBe(field);
    expect(field.selectionEnd - field.selectionStart).toBe(pix.copyPaste.length);
  });

  it("hides an expired QR code and keeps the invoice as the way to pay", () => {
    render(
      <PatientPixPayment
        pix={{ ...pix, expiresAt: "2020-01-01T00:00:00-03:00" }}
        paymentUrl={invoiceUrl}
      />,
    );
    expect(screen.queryByRole("img", { name: "QR code do PIX" })).toBeNull();
    expect(screen.queryByLabelText("PIX copia e cola")).toBeNull();
    expect(screen.getByText(/Este QR code do PIX venceu/)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Pagar com PIX" })).toHaveAttribute("href", invoiceUrl);
  });

  it("counts down the validity every second and swaps to a new-PIX button at zero", () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date("2026-11-04T12:00:00Z"));
      render(
        <PatientPixPayment
          pix={{ ...pix, expiresAt: "2026-11-04T12:01:05Z" }}
          paymentUrl={invoiceUrl}
        />,
      );
      expect(screen.getByText(/Expira em 1:05/)).toBeTruthy();
      act(() => {
        vi.advanceTimersByTime(5000);
      });
      expect(screen.getByText(/Expira em 1:00/)).toBeTruthy();
      act(() => {
        vi.advanceTimersByTime(60000);
      });
      expect(screen.getByRole("button", { name: "Gerar novo PIX" })).toBeTruthy();
      expect(screen.queryByLabelText("PIX copia e cola")).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("without a valid PIX falls back to the invoice link only", () => {
    render(<PatientPixPayment pix={null} paymentUrl={invoiceUrl} />);
    expect(screen.queryByRole("img")).toBeNull();
    expect(screen.getByRole("link", { name: "Pagar com PIX" })).toBeTruthy();
  });

  it("drops a PIX that fails the BR Code or PNG checks", () => {
    expect(safePatientPix(pix)).toEqual(pix);
    expect(safePatientPix({ ...pix, copyPaste: `${body}0000` })).toBeNull();
    expect(safePatientPix({ ...pix, qrCodeBase64: "PHN2Zz4=".repeat(20) })).toBeNull();
    expect(safePatientPix({ ...pix, expiresAt: "amanhã" })).toBeNull();
    expect(safePatientPix("x")).toBeNull();
  });

  it("matches only the first installment of exactly one pending plan contract", () => {
    const pending = [{ contractId, amountCents: 3990, dueDate: "2026-10-22" }];
    expect(matchPendingPlanContract(openItem, pending)).toBe(contractId);
    expect(matchPendingPlanContract({ ...openItem, installmentNumber: 2 }, pending)).toBeNull();
    expect(matchPendingPlanContract({ ...openItem, amountCents: 4990 }, pending)).toBeNull();
    expect(matchPendingPlanContract({ ...openItem, paymentUrl: invoiceUrl }, pending)).toBeNull();
    expect(
      matchPendingPlanContract(openItem, [...pending, { ...pending[0], contractId: "other" }]),
    ).toBeNull();
    expect(matchPendingPlanContract(openItem, undefined)).toBeNull();
  });

  it("'Gerar PIX' resumes the plan contract and shows the PIX in the list", async () => {
    m.resume.mockResolvedValue({
      status: "CREATED",
      paymentUrl: invoiceUrl,
      pix,
      benefitActivated: false,
    });
    renderPanel();
    expect(screen.queryByText("Pedir o PIX à equipe no WhatsApp")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Gerar PIX" }));
    await screen.findByRole("img", { name: "QR code do PIX" });
    expect(m.resume).toHaveBeenCalledWith(contractId);
    expect(screen.getByRole("link", { name: "Abrir fatura" })).toBeTruthy();
  });

  it("keeps the WhatsApp fallback when the resume fails or no contract matches", async () => {
    m.refuse = true;
    renderPanel();
    fireEvent.click(screen.getByRole("button", { name: "Gerar PIX" }));
    await screen.findByText("Pedir o PIX à equipe no WhatsApp");
    cleanup();
    renderPanel([]);
    expect(screen.queryByRole("button", { name: "Gerar PIX" })).toBeNull();
    expect(screen.getByText("Pedir o PIX à equipe no WhatsApp")).toBeTruthy();
  });

  it("says the PIX is being checked when the resume is UNKNOWN", async () => {
    m.resume.mockResolvedValue({ status: "UNKNOWN", paymentUrl: null, benefitActivated: false });
    renderPanel();
    fireEvent.click(screen.getByRole("button", { name: "Gerar PIX" }));
    await waitFor(() => expect(screen.getByText(/Seu PIX está em verificação/)).toBeTruthy());
  });
});

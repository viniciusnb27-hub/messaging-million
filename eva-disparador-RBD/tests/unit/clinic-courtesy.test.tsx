import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ClinicCourtesyCard } from "@/components/eva/ClinicCourtesyCard";
import {
  clinicCourtesyBadges,
  clinicCourtesySetSummary,
  courtesyStatusText,
  fetchClinicCourtesyClients,
  fetchClinicCourtesyImported,
  lsxStatusText,
  parseClinicCourtesy,
  setClinicCourtesy,
} from "@/lib/eva/clinic-courtesy";
import { patientCourtesy } from "@/lib/patient-plan-client";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } },
}));

const courtesy = (extra: Record<string, unknown> = {}) => ({
  courtesyId: "k1",
  clientId: "c1",
  status: "ATIVA",
  effectiveStatus: "ATIVA",
  expired: false,
  startsAt: "2026-10-24T13:00:00Z",
  endsAt: "2026-11-23T03:00:00Z",
  lastDay: "2026-11-22",
  reason: "Importação LSX",
  testAccount: false,
  closedAt: null,
  closeReason: null,
  cpfMasked: "***.***.***-25",
  ...extra,
});
const detail = (
  extra: Record<string, unknown> = {},
  courtesyExtra: Record<string, unknown> = {},
) => ({
  data: {
    allowed: true,
    enabled: true,
    courtesy: courtesy(courtesyExtra),
    financialStatus: "PAGANTE",
    ownPlan: false,
    history: [
      {
        action: "GRANT",
        statusAfter: "ATIVA",
        reason: "Importação LSX",
        occurredAt: "2026-10-24T13:00:00Z",
      },
    ],
    externalEffects: false,
    ...extra,
  },
  error: null,
});

beforeEach(() => {
  mocks.rpc.mockReset();
  mocks.invoke.mockReset();
  mocks.invoke.mockResolvedValue({ data: { ok: true, lsxEnabled: true }, error: null });
});
afterEach(cleanup);

describe("clinic courtesy badges", () => {
  const row = (extra: Record<string, unknown>) => ({
    clientId: "c1",
    financialStatus: "PAGANTE",
    billingMode: "COURTESY",
    courtesyGoverns: true,
    courtesy: parseClinicCourtesy(courtesy()),
    ...extra,
  });

  it("shows Cortesia até DD/MM apart from Pagante", () => {
    expect(clinicCourtesyBadges(row({}))).toEqual([{ label: "Cortesia até 22/11", tone: "info" }]);
  });

  it("keeps Pagante for a real payer, even with the staff courtesy or an unused 30-day one", () => {
    expect(clinicCourtesyBadges(row({ courtesy: null, courtesyGoverns: false }))).toEqual([
      { label: "Pagante", tone: "success" },
    ]);
    expect(clinicCourtesyBadges(row({ courtesyGoverns: false, billingMode: null }))[0].label).toBe(
      "Pagante",
    );
  });

  it("names an ended, converted or test courtesy and shows nothing without data", () => {
    const ended = parseClinicCourtesy(courtesy({ effectiveStatus: "ENCERRADA", expired: true }));
    expect(
      clinicCourtesyBadges(
        row({ financialStatus: "CANCELADO", courtesyGoverns: false, courtesy: ended }),
      ),
    ).toEqual([{ label: "Cortesia encerrada em 22/11", tone: "neutral" }]);
    const converted = parseClinicCourtesy(
      courtesy({ status: "CONVERTIDA", effectiveStatus: "CONVERTIDA", testAccount: true }),
    );
    expect(
      clinicCourtesyBadges(
        row({ financialStatus: "CANCELADO", courtesyGoverns: false, courtesy: converted }),
      ).map((badge) => badge.label),
    ).toEqual(["Cortesia convertida em cobrança", "Teste"]);
    expect(clinicCourtesyBadges(undefined)).toEqual([]);
    expect(
      clinicCourtesyBadges(
        row({ financialStatus: "PENDENTE", courtesy: null, courtesyGoverns: false }),
      ),
    ).toEqual([]);
  });

  it("rejects malformed rows and never shows an unmasked CPF", () => {
    expect(parseClinicCourtesy({ ...courtesy(), status: "PAGO" })).toBeNull();
    expect(parseClinicCourtesy({ ...courtesy(), lastDay: "22/11/2026" })).toBeNull();
    expect(parseClinicCourtesy({ ...courtesy(), cpfMasked: "52998224725" })?.cpfMasked).toBeNull();
  });

  it("loads the list badges only for the C-Level", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: { allowed: false, clients: [] }, error: null });
    expect(await fetchClinicCourtesyClients("e1", ["c1"])).toBeNull();
    mocks.rpc.mockResolvedValueOnce({
      data: { allowed: true, enabled: true, clients: [row({})] },
      error: null,
    });
    const rows = await fetchClinicCourtesyClients("e1", ["c1"]);
    expect(rows?.get("c1")?.courtesyGoverns).toBe(true);
    expect(mocks.rpc).toHaveBeenLastCalledWith("eva_clinic_courtesy_list", {
      p_empresa: "e1",
      p_client_ids: ["c1"],
    });
  });
});

describe("patient courtesy in the portal", () => {
  const financial = (extra: Record<string, unknown>) =>
    ({
      role: "holder",
      contractId: null,
      financialStatus: "PAGANTE",
      coverageUntil: "2026-11-23T03:00:00Z",
      canConsultPaid: true,
      contracts: [],
      billingMode: "COURTESY",
      clinicCourtesyId: "k1",
      courtesyStatus: "ATIVA",
      courtesyLastDay: "2026-11-22",
      ...extra,
    }) as Parameters<typeof patientCourtesy>[0];

  it("reads an active or ended 30-day courtesy", () => {
    expect(patientCourtesy(financial({}))).toEqual({ status: "ATIVA", lastDay: "2026-11-22" });
    expect(
      patientCourtesy(financial({ financialStatus: "CANCELADO", courtesyStatus: "ENCERRADA" })),
    ).toEqual({ status: "ENCERRADA", lastDay: "2026-11-22" });
  });

  it("ignores the staff courtesy and contradictions", () => {
    expect(patientCourtesy(financial({ clinicCourtesyId: undefined }))).toBeNull();
    expect(patientCourtesy(financial({ financialStatus: "CANCELADO" }))).toBeNull();
    expect(patientCourtesy(financial({ courtesyStatus: "ENCERRADA" }))).toBeNull();
  });
});

describe("ClinicCourtesyCard", () => {
  it("renders nothing for someone who is not the C-Level or a client without courtesy", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: { allowed: false }, error: null });
    const { container } = render(<ClinicCourtesyCard empresaId="e1" clientId="c1" />);
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalledTimes(1));
    expect(container).toBeEmptyDOMElement();
  });

  it("shows the courtesy and converts it with a reason, without creating a charge", async () => {
    mocks.rpc
      .mockResolvedValueOnce(detail())
      .mockResolvedValueOnce({ data: { status: "CONVERTIDA", chargeCreated: false }, error: null })
      .mockResolvedValueOnce(detail({}, { status: "CONVERTIDA", effectiveStatus: "CONVERTIDA" }));
    render(<ClinicCourtesyCard empresaId="e1" clientId="c1" />);
    expect(await screen.findByText("Cortesia ativa")).toBeInTheDocument();
    expect(screen.getByText("***.***.***-25")).toBeInTheDocument();
    expect(screen.getByText("22/11")).toBeInTheDocument();
    const convert = screen.getByRole("button", { name: "Converter em cobrança" });
    expect(convert).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Motivo da alteração"), {
      target: { value: "Paciente real, passa a pagar" },
    });
    fireEvent.click(convert);
    expect(await screen.findByText(/verá a contratação do plano no portal/)).toBeInTheDocument();
    expect(mocks.rpc.mock.calls[1]).toEqual([
      "eva_clinic_courtesy_convert",
      { p_empresa: "e1", p_courtesy_id: "k1", p_reason: "Paciente real, passa a pagar" },
    ]);
    expect(await screen.findByText("Convertida em cobrança")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Encerrar" })).toBeNull();
  });

  it("extends, ends and marks as test", async () => {
    mocks.rpc
      .mockResolvedValueOnce(detail())
      .mockResolvedValueOnce({ data: {}, error: null })
      .mockResolvedValueOnce(detail())
      .mockResolvedValueOnce({ data: {}, error: null })
      .mockResolvedValueOnce(detail({}, { testAccount: true }));
    render(<ClinicCourtesyCard empresaId="e1" clientId="c1" />);
    await screen.findByText("Cortesia ativa");
    fireEvent.change(screen.getByLabelText("Motivo da alteração"), {
      target: { value: "Mais prazo" },
    });
    fireEvent.change(screen.getByLabelText("Dias a mais"), { target: { value: "10" } });
    fireEvent.click(screen.getByRole("button", { name: "Estender" }));
    expect(await screen.findByText("Cortesia estendida por 10 dias.")).toBeInTheDocument();
    expect(mocks.rpc.mock.calls[1]).toEqual([
      "eva_clinic_courtesy_extend",
      { p_empresa: "e1", p_courtesy_id: "k1", p_reason: "Mais prazo", p_days: 10 },
    ]);
    fireEvent.change(screen.getByLabelText("Motivo da alteração"), {
      target: { value: "Conta interna" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Marcar como teste" }));
    expect(await screen.findByText("Marcada como conta de teste.")).toBeInTheDocument();
    expect(mocks.rpc.mock.calls[3][1]).toMatchObject({ p_is_test: true });
    expect(screen.getByRole("button", { name: "Converter em cobrança" })).toBeDisabled();
  });

  it("explains a refusal from the database", async () => {
    mocks.rpc
      .mockResolvedValueOnce(detail())
      .mockResolvedValueOnce({ data: null, error: { message: "clinic_courtesy_disabled" } });
    render(<ClinicCourtesyCard empresaId="e1" clientId="c1" />);
    await screen.findByText("Cortesia ativa");
    fireEvent.change(screen.getByLabelText("Motivo da alteração"), {
      target: { value: "Mais prazo" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Estender" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("flag eva.clinic_courtesy");
    expect(mocks.rpc.mock.calls[1][0]).toBe("eva_clinic_courtesy_extend");
  });

  it("shows Sem cortesia to the Diretoria and turns it on with a term and a reason", async () => {
    mocks.rpc
      .mockResolvedValueOnce({
        data: { allowed: true, enabled: true, courtesy: null, financialStatus: null, history: [] },
        error: null,
      })
      .mockResolvedValueOnce({
        data: {
          results: [{ clientId: "c1", outcome: "GRANTED", skipReason: null, lsx: "QUEUED" }],
          lsxQueued: 1,
        },
        error: null,
      })
      .mockResolvedValueOnce(
        detail({ lsx: { status: "VERIFIED", active: true, code: "updated" } }),
      );
    render(<ClinicCourtesyCard empresaId="e1" clientId="c1" />);
    expect(await screen.findByText("Sem cortesia")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Cortesia: ativar" }));
    fireEvent.change(screen.getByLabelText("Prazo da cortesia em dias"), {
      target: { value: "15" },
    });
    const confirm = screen.getByRole("button", { name: "Confirmar" });
    expect(confirm).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Motivo da cortesia"), {
      target: { value: "Diretoria autorizou" },
    });
    fireEvent.click(confirm);
    expect(await screen.findByText("1 ativada(s) · LSX atualizada agora")).toBeInTheDocument();
    expect(mocks.rpc.mock.calls[1]).toEqual([
      "eva_clinic_courtesy_set",
      {
        p_empresa: "e1",
        p_client_ids: ["c1"],
        p_enabled: true,
        p_reason: "Diretoria autorizou",
        p_days: 15,
      },
    ]);
    expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-courtesy-lsx-sync", { body: {} });
    expect(await screen.findByText("Cortesia até 22/11")).toBeInTheDocument();
    expect(screen.getByText("Ativo na LSX")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Cortesia: desativar" })).toBeInTheDocument();
  });
});

describe("Diretoria courtesy actions", () => {
  it("summarizes skips, existing courtesies and an LSX queue that waits", () => {
    expect(
      clinicCourtesySetSummary({
        results: [
          { clientId: "a", outcome: "GRANTED", skipReason: null, lsx: "QUEUED" },
          { clientId: "b", outcome: "EXISTING", skipReason: null, lsx: "QUEUED" },
          { clientId: "c", outcome: "SKIPPED", skipReason: "ALREADY_PAGANTE", lsx: null },
        ],
        lsxQueued: 2,
        lsxApplied: false,
      }),
    ).toBe(
      "1 ativada(s) · 1 já estava(m) ativa(s) · não alterado: já paga um plano · LSX na fila: aplica assim que a integração com a LSX estiver ligada",
    );
  });

  it("does not call the Edge when nothing went to LSX and survives an Edge failure", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: { results: [{ clientId: "c1", outcome: "REVOKED", lsx: "NO_BINDING" }], lsxQueued: 0 },
      error: null,
    });
    expect((await setClinicCourtesy("e1", ["c1"], false, "Diretoria desligou")).lsxApplied).toBe(
      null,
    );
    expect(mocks.invoke).not.toHaveBeenCalled();
    mocks.rpc.mockResolvedValueOnce({
      data: { results: [{ clientId: "c1", outcome: "REVOKED", lsx: "QUEUED" }], lsxQueued: 1 },
      error: null,
    });
    mocks.invoke.mockRejectedValueOnce(new Error("offline"));
    expect((await setClinicCourtesy("e1", ["c1"], false, "Diretoria desligou")).lsxApplied).toBe(
      null,
    );
  });

  it("reads the imported patients and the LSX line", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: { allowed: false, clients: [] }, error: null });
    expect(await fetchClinicCourtesyImported("e1")).toBeNull();
    mocks.rpc.mockResolvedValueOnce({
      data: {
        allowed: true,
        clients: [
          {
            clientId: "c1",
            name: "Paciente",
            courtesy: courtesy(),
            lsx: { status: "REVIEW", active: false, code: "lsx_suspension_manual_review" },
          },
        ],
      },
      error: null,
    });
    const rows = await fetchClinicCourtesyImported("e1");
    expect(courtesyStatusText(rows?.[0].courtesy)).toBe("Cortesia até 22/11");
    expect(lsxStatusText(rows?.[0].lsx)).toBe("LSX: não deu para inativar (inativar à mão na LSX)");
    expect(courtesyStatusText(null)).toBe("Sem cortesia");
    expect(lsxStatusText({ status: "READY", active: true, code: null, updatedAt: "" })).toBe(
      "LSX: aguardando ativar",
    );
  });
});

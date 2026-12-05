import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientCompanyPendingPage from "@/components/patient/PatientCompanyPendingPage";

const auth = vi.hoisted(() => ({
  value: {
    session: { state: "authenticated", pinConfigured: true, user: { id: "patient-owner" } },
    lock: vi.fn(),
  },
  request: vi.fn(),
}));

vi.mock("@/hooks/usePatientAuth", () => ({ usePatientAuth: () => auth.value }));
vi.mock("@/lib/patient-auth-client", () => ({ patientAuthRequest: auth.request }));

describe("PatientCompanyPendingPage", () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("shows only the authenticated patient's pending document request", async () => {
    auth.request.mockResolvedValue({
      requests: [
        {
          id: "request-1",
          cnpj: "11222333000181",
          status: "PENDING_DOCUMENTS",
          requiredDocuments: [
            "latest_articles_of_association",
            "mobimedical_adherence_term",
            "mobimedical_contract",
          ],
          createdAt: "2026-10-08T12:00:00Z",
        },
      ],
    });
    render(
      <MemoryRouter>
        <PatientCompanyPendingPage />
      </MemoryRouter>,
    );

    expect(await screen.findByText("Empresa com documentação pendente")).toBeInTheDocument();
    expect(screen.getByText("CNPJ: 11.222.333/0001-81")).toBeInTheDocument();
    expect(screen.getByText("Contrato social mais recente")).toBeInTheDocument();
    expect(screen.getByText("Termo de adesão MobiMedical")).toBeInTheDocument();
    expect(screen.getByText("Contrato MobiMedical")).toBeInTheDocument();
    expect(
      screen.getByText(/não libera atendimento, consulta ou acesso de gestão/i),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: /enviar documento|assinar|ativar empresa/i }),
    ).not.toBeInTheDocument();
    // Not a dead end: the next step is sending the documents to the team.
    expect(screen.getByRole("heading", { name: "Próximo passo" })).toBeInTheDocument();
    const whatsapp = screen.getByRole("link", { name: "Enviar documentos pelo WhatsApp" });
    expect(whatsapp).toHaveAttribute("href", expect.stringMatching(/^https:\/\/wa\.me\//));
    expect(whatsapp.getAttribute("href")).not.toContain("11222333000181");
    await waitFor(() =>
      expect(auth.request).toHaveBeenCalledWith("/company/requests", { action: "list" }),
    );
  });

  it("ignores an obsolete company lookup after the CNPJ changes", async () => {
    const secondCnpj = "12ABC34501DE35";
    const firstLookup: { signal?: AbortSignal; resolve?: (value: Response) => void } = {};
    const fetchMock = vi.fn((_url: string, init: RequestInit) => {
      const body = JSON.parse(String(init.body)) as { cnpj: string };
      if (body.cnpj === "11222333000181") {
        firstLookup.signal = init.signal ?? undefined;
        return new Promise<Response>((resolve) => {
          firstLookup.resolve = resolve;
        });
      }
      return Promise.resolve(
        Response.json({
          reference: {
            cnpj: secondCnpj,
            companyName: "Segunda Empresa Ltda",
            tradeName: null,
            address: null,
            municipality: null,
            uf: null,
            cep: null,
            source: "YATTA_COFRE_CNPJ",
            referenceOnly: true,
          },
        }),
      );
    });
    vi.stubGlobal("fetch", fetchMock);
    auth.request.mockResolvedValue({ requests: [] });
    render(
      <MemoryRouter>
        <PatientCompanyPendingPage />
      </MemoryRouter>,
    );
    await screen.findByRole("heading", { name: "Iniciar solicitação" });
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
    fireEvent.click(screen.getByRole("button", { name: "Consultar CNPJ" }));
    await waitFor(() => expect(firstLookup.resolve).toBeTypeOf("function"));

    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: secondCnpj } });
    expect(firstLookup.signal?.aborted).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "Consultar CNPJ" }));
    expect(await screen.findByLabelText("Razão social")).toHaveValue("Segunda Empresa Ltda");
    await firstLookup.resolve!(
      Response.json({
        reference: {
          cnpj: "11222333000181",
          companyName: "Primeira Empresa Ltda",
          tradeName: null,
          address: null,
          municipality: null,
          uf: null,
          cep: null,
          source: "YATTA_COFRE_CNPJ",
          referenceOnly: true,
        },
      }),
    );
    expect(screen.getByLabelText("Razão social")).toHaveValue("Segunda Empresa Ltda");
    expect(screen.queryByDisplayValue("Primeira Empresa Ltda")).not.toBeInTheDocument();
  });

  it("hides an old user's request list when authenticated identity changes", async () => {
    let finishFirst!: (value: {
      requests: Array<{
        id: string;
        cnpj: string;
        status: "PENDING_DOCUMENTS";
        requiredDocuments: string[];
        createdAt: string;
      }>;
    }) => void;
    auth.value.session = { state: "authenticated", pinConfigured: true, user: { id: "owner-one" } };
    auth.request
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            finishFirst = resolve;
          }),
      )
      .mockResolvedValueOnce({ requests: [] });
    const view = render(
      <MemoryRouter>
        <PatientCompanyPendingPage />
      </MemoryRouter>,
    );
    await waitFor(() => expect(finishFirst).toBeTypeOf("function"));

    auth.value.session = { state: "authenticated", pinConfigured: true, user: { id: "owner-two" } };
    view.rerender(
      <MemoryRouter>
        <PatientCompanyPendingPage />
      </MemoryRouter>,
    );
    await waitFor(() => expect(auth.request).toHaveBeenCalledTimes(2));
    finishFirst({
      requests: [
        {
          id: "old-owner-request",
          cnpj: "11222333000181",
          status: "PENDING_DOCUMENTS",
          requiredDocuments: [],
          createdAt: "2026-10-08",
        },
      ],
    });
    await waitFor(() =>
      expect(screen.getByRole("heading", { name: "Iniciar solicitação" })).toBeInTheDocument(),
    );
    expect(screen.queryByText("CNPJ: 11.222.333/0001-81")).not.toBeInTheDocument();
  });
});

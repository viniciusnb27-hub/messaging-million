import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
const order = vi.fn();
const from = vi.fn(() => ({ select: () => ({ order }) }));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));

vi.mock("../src/lib/supabase", () => ({ supabase: { rpc, from } }));

const {
  MANAGE_PERMISSION_MESSAGE,
  buildCreateSellerInput,
  createSellerCommand,
  createSellerNotice,
  fetchSalesTeamContext,
  linkSellerAccessCommand,
  mapSalesTeamContext,
  mapTeamSummaryRow,
  setSellerStatusCommand,
  teamStatusFromSeller,
  toTeamCommandError,
  transferSellerPortfolioCommand,
  validateConnectedSeller,
} = await import("../src/lib/team-commands");
const { platformRepository } = await import("../src/repositories/platform");

const ORG = "a6100000-0000-4000-8000-00000000000a";

describe("team list with the database connected", () => {
  it("returns active sellers as ATIVO, so the customer form can offer them", async () => {
    order.mockResolvedValueOnce({
      data: [
        { id: "seller-1", full_name: "Vendedora Exemplo", status: "ACTIVE", team_role: "SELLER" },
        {
          id: "seller-2",
          full_name: "Vendedor Suspenso",
          status: "SUSPENDED",
          team_role: "SELLER",
        },
      ],
      error: null,
    });
    const rows = await platformRepository.team();
    expect(from).toHaveBeenCalledWith("v_team_summary");
    expect(rows.filter((member) => member.status === "ATIVO").map((member) => member.id)).toEqual([
      "seller-1",
    ]);
  });
});

describe("team-commands mapping", () => {
  it("translates the database status for every screen that lists sellers", () => {
    expect(teamStatusFromSeller("ACTIVE")).toBe("ATIVO");
    expect(teamStatusFromSeller("SUSPENDED")).toBe("INATIVO");
    expect(teamStatusFromSeller("INACTIVE")).toBe("INATIVO");
  });

  it("maps a v_team_summary row with supervisor, access and portfolio", () => {
    const row = mapTeamSummaryRow({
      id: "seller-1",
      organization_id: ORG,
      full_name: "Vendedora Exemplo",
      employee_number: null,
      referral_code: "VEND001",
      status: "ACTIVE",
      team_name: "Equipe Centro",
      sales_this_month: "3",
      team_id: "team-1",
      team_role: "SELLER",
      supervisor_seller_id: "sup-1",
      supervisor_name: "Supervisora Exemplo",
      access_linked: false,
      access_status: "NONE",
      portfolio_count: 12,
    });
    expect(row).toMatchObject({
      id: "seller-1",
      name: "Vendedora Exemplo",
      role: "Vendedor",
      team: "Equipe Centro",
      referral: "VEND001",
      sales: 3,
      status: "ATIVO",
      sellerStatus: "ACTIVE",
      supervisorId: "sup-1",
      accessLinked: false,
      portfolioCount: 12,
    });
  });

  it("marks supervisors and sellers without team", () => {
    const row = mapTeamSummaryRow({
      id: "sup-1",
      full_name: "Supervisora Exemplo",
      referral_code: "VEND002",
      status: "SUSPENDED",
      team_name: null,
      team_role: "SUPERVISOR",
    });
    expect(row.role).toBe("Supervisor");
    expect(row.team).toBe("Sem equipe");
    expect(row.status).toBe("INATIVO");
    expect(row.sellerStatus).toBe("SUSPENDED");
  });

  it("reads the screen context defensively", () => {
    expect(
      mapSalesTeamContext({
        organizationId: ORG,
        canManage: true,
        currentSellerId: null,
        teams: [{ id: "team-1", name: "Equipe Centro" }, { id: "", name: "sem id" }, null],
      }),
    ).toEqual({
      organizationId: ORG,
      canManage: true,
      currentSellerId: null,
      teams: [{ id: "team-1", name: "Equipe Centro" }],
    });
    expect(mapSalesTeamContext(null).canManage).toBe(false);
  });
});

describe("team-commands form", () => {
  const base = {
    name: "Vendedora Exemplo",
    email: "",
    team: "",
    supervisor: "",
    referralCode: "",
    teamRole: "SELLER" as const,
  };

  it("only requires the name in connected mode", () => {
    expect(validateConnectedSeller(base)).toEqual({});
    expect(validateConnectedSeller({ ...base, name: "Al" })).toEqual({
      name: "Informe o nome completo.",
    });
  });

  it("checks optional fields only when filled", () => {
    expect(
      validateConnectedSeller({
        ...base,
        email: "sem-arroba",
        referralCode: "com espaço",
        teamRole: "SUPERVISOR",
        supervisor: "sup-1",
      }),
    ).toEqual({
      email: "Informe um e-mail válido.",
      referralCode: "Use de 3 a 30 letras, números, - ou _, sem espaços.",
      supervisor: "Supervisor não tem supervisor.",
    });
  });

  it("builds the create input without empty fields", () => {
    expect(buildCreateSellerInput(ORG, base, "key-1")).toEqual({
      organizationId: ORG,
      fullName: "Vendedora Exemplo",
      teamRole: "SELLER",
      idempotencyKey: "key-1",
    });
    expect(
      buildCreateSellerInput(ORG, {
        ...base,
        name: "  Vendedora Exemplo ",
        email: " Vendedora@Exemplo.test ",
        team: " Equipe Centro ",
        supervisor: "sup-1",
        referralCode: "vend-10",
      }),
    ).toEqual({
      organizationId: ORG,
      fullName: "Vendedora Exemplo",
      teamRole: "SELLER",
      teamName: "Equipe Centro",
      supervisorSellerId: "sup-1",
      referralCode: "VEND-10",
      accessEmail: "vendedora@exemplo.test",
    });
  });

  it("explains what happened with the access account", () => {
    expect(createSellerNotice({ referralCode: "VEND001", accessStatus: "NONE" })).toContain(
      "código VEND001",
    );
    expect(createSellerNotice({ referralCode: "VEND001", accessStatus: "LINKED" })).toContain(
      "conta de acesso ficou ligada",
    );
    expect(createSellerNotice({ referralCode: "VEND001", accessStatus: "NOT_FOUND" })).toContain(
      "Ainda não há conta de acesso",
    );
  });
});

describe("team-commands against Supabase", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("asks the database for the context by tenant slug", async () => {
    rpc.mockResolvedValueOnce({
      data: { organizationId: ORG, canManage: false, teams: [] },
      error: null,
    });
    await expect(fetchSalesTeamContext("luto-cruzeiro")).resolves.toMatchObject({
      organizationId: ORG,
      canManage: false,
    });
    expect(rpc).toHaveBeenCalledWith("sales_team_context", {
      input: { tenantSlug: "luto-cruzeiro" },
    });
  });

  it("creates a seller through command_create_seller", async () => {
    rpc.mockResolvedValueOnce({
      data: { sellerId: "seller-1", referralCode: "VEND001", accessStatus: "NONE" },
      error: null,
    });
    const result = await createSellerCommand({
      organizationId: ORG,
      fullName: "Vendedora Exemplo",
      teamRole: "SELLER",
      idempotencyKey: "key-1",
    });
    expect(result.sellerId).toBe("seller-1");
    expect(rpc).toHaveBeenCalledWith("command_create_seller", {
      input: {
        organizationId: ORG,
        fullName: "Vendedora Exemplo",
        teamRole: "SELLER",
        idempotencyKey: "key-1",
      },
    });
  });

  it("sends status, transfer and access commands with minimal payloads", async () => {
    rpc.mockResolvedValue({ data: {}, error: null });
    await setSellerStatusCommand({ sellerId: "seller-1", status: "SUSPENDED", reason: "  " });
    await transferSellerPortfolioCommand({ fromSellerId: "seller-1", toSellerId: "seller-2" });
    await linkSellerAccessCommand({ sellerId: "seller-1", email: " Acesso@Exemplo.test " });
    await linkSellerAccessCommand({ sellerId: "seller-1", unlink: true });
    expect(rpc.mock.calls).toEqual([
      ["command_set_seller_status", { input: { sellerId: "seller-1", status: "SUSPENDED" } }],
      [
        "command_transfer_seller_portfolio",
        { input: { fromSellerId: "seller-1", toSellerId: "seller-2" } },
      ],
      [
        "command_link_seller_access",
        { input: { sellerId: "seller-1", email: "acesso@exemplo.test" } },
      ],
      ["command_link_seller_access", { input: { sellerId: "seller-1", unlink: true } }],
    ]);
  });

  it("turns a permission refusal into a plain message", async () => {
    rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "42501", message: "permission denied" },
    });
    await expect(
      setSellerStatusCommand({ sellerId: "seller-1", status: "SUSPENDED" }),
    ).rejects.toThrow(MANAGE_PERMISSION_MESSAGE);
  });

  it("keeps the database rule message and falls back when it is empty", () => {
    expect(
      toTeamCommandError(
        { code: "23505", message: "Já existe um vendedor com o código de indicação VEND001." },
        "x",
      ).message,
    ).toBe("Já existe um vendedor com o código de indicação VEND001.");
    expect(toTeamCommandError({ code: "XX000", message: "" }, "Falhou.").message).toBe("Falhou.");
  });
});

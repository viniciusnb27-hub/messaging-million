import { describe, expect, it } from "vitest";
import { parseTenantConfig, resolveModules, type PlatformModule } from "@yatta/tenant-config";
import celomarTenant from "../../../tenants/celomar-patrimonio.json";
import lutoTenant from "../../../tenants/luto-cruzeiro.json";
import { buildNavigation, resolvePageTitle } from "../src/components/navigation";
import {
  mapSnapshot,
  memberActions,
  parseAuthRedirect,
  sessionFromEmailLink,
  setPasswordRedirectUrl,
  validateInvite,
  validateNewPassword,
  type StaffAccessSnapshot,
  type StaffMember,
} from "../src/lib/staff-access";

function hasModuleFor(raw: unknown) {
  const tenant = parseTenantConfig(raw);
  const modules = new Set(resolveModules(tenant.modules));
  return {
    hasModule: (module: PlatformModule) => modules.has(module),
    isFlow: tenant.product.commercialProductCode === "EVA_FLOW",
  };
}

function menuLinks(raw: unknown, canManageStaff?: boolean) {
  const context = hasModuleFor(raw);
  return buildNavigation({ ...context, canManageStaff }).flatMap((group) =>
    group.items.map((item) => item.to),
  );
}

describe("menu de acessos da equipe", () => {
  it("só aparece para administrador, na Cruzeiro do Sul e no Celomar", () => {
    expect(menuLinks(lutoTenant)).not.toContain("/acessos");
    expect(menuLinks(lutoTenant, false)).not.toContain("/acessos");
    expect(menuLinks(lutoTenant, true)).toContain("/acessos");
    expect(menuLinks(celomarTenant)).not.toContain("/acessos");
    expect(menuLinks(celomarTenant, true)).toContain("/acessos");
  });

  it("não muda o resto do menu do Celomar", () => {
    const without = menuLinks(celomarTenant, false);
    const withAdmin = menuLinks(celomarTenant, true).filter((to) => to !== "/acessos");
    expect(withAdmin).toEqual(without);
    expect(menuLinks(celomarTenant, true).filter((to) => to === "/acessos")).toHaveLength(1);
  });

  it("tem título neutro", () => {
    const { hasModule, isFlow } = hasModuleFor(lutoTenant);
    expect(resolvePageTitle({ pathname: "/acessos", hasModule, isFlow, fallback: "x" })).toBe(
      "Acessos da equipe",
    );
  });
});

describe("validação da senha nova", () => {
  it("exige tamanho, letras e números e confirmação igual", () => {
    expect(validateNewPassword("curta1", "curta1")).toMatch(/pelo menos 8/);
    expect(validateNewPassword("somenteletras", "somenteletras")).toMatch(/letras e números/);
    expect(validateNewPassword("12345678", "12345678")).toMatch(/letras e números/);
    expect(validateNewPassword("senhaBoa123", "senhaBoa124")).toMatch(/não são iguais/);
    expect(validateNewPassword(" senhaBoa123", " senhaBoa123")).toMatch(/espaço/);
    expect(validateNewPassword("senhaBoa123", "senhaBoa123")).toBeUndefined();
  });

  it("não aceita senha com o e-mail", () => {
    expect(validateNewPassword("mariana2026x", "mariana2026x", "mariana@exemplo.test")).toMatch(
      /e-mail/,
    );
  });
});

describe("convite", () => {
  const roles = [
    { code: "OWNER", name: "Administrador", isAdmin: true },
    { code: "SELLER", name: "Vendedor", isAdmin: false },
  ];

  it("exige e-mail válido e papel existente", () => {
    expect(validateInvite({ fullName: "", email: "x", roleCode: "" }, roles)).toEqual({
      email: "Informe um e-mail válido.",
      roleCode: "Escolha o papel.",
    });
    expect(
      validateInvite({ fullName: "", email: "a@b.test", roleCode: "HACKER" }, roles).roleCode,
    ).toBe("Escolha o papel.");
    expect(
      validateInvite({ fullName: "Ana Teste", email: "a@b.test", roleCode: "SELLER" }, roles),
    ).toEqual({});
  });
});

describe("link do e-mail", () => {
  it("lê o tipo do link e traduz link vencido", () => {
    expect(parseAuthRedirect("#access_token=x&type=invite", "")).toEqual({
      type: "invite",
      error: null,
    });
    expect(parseAuthRedirect("", "?type=recovery&code=abc").type).toBe("recovery");
    expect(
      parseAuthRedirect("#error=access_denied&error_code=otp_expired&error_description=x", "")
        .error,
    ).toMatch(/expirou/);
    expect(parseAuthRedirect("#type=qualquer", "").type).toBeNull();
  });

  it("monta o endereço da tela de senha", () => {
    expect(setPasswordRedirectUrl("https://luto-teste.yattatecnologia.com/")).toBe(
      "https://luto-teste.yattatecnologia.com/definir-senha",
    );
  });
});

describe("travas da lista", () => {
  const admin: StaffMember = {
    membershipId: "m1",
    profileId: "p1",
    fullName: "Admin",
    email: "admin@exemplo.test",
    status: "ACTIVE",
    joinedAt: null,
    isSelf: false,
    roles: [{ code: "OWNER", name: "Administrador", isAdmin: true }],
  };
  const self: StaffMember = { ...admin, membershipId: "m0", isSelf: true };

  it("não deixa desligar o único administrador ativo nem a si mesmo", () => {
    const onlyAdmin: StaffAccessSnapshot = { members: [admin], invitations: [], roles: [] };
    expect(memberActions(admin, onlyAdmin).canSuspend).toBe(false);
    expect(memberActions(admin, onlyAdmin).lastAdmin).toBe(true);

    const twoAdmins: StaffAccessSnapshot = { members: [self, admin], invitations: [], roles: [] };
    expect(memberActions(admin, twoAdmins).canSuspend).toBe(true);
    expect(memberActions(self, twoAdmins)).toMatchObject({
      canSuspend: false,
      canChangeRole: false,
    });
  });

  it("religar só vale para desligado", () => {
    const suspended = { ...admin, status: "SUSPENDED" as const };
    const snapshot: StaffAccessSnapshot = {
      members: [self, suspended],
      invitations: [],
      roles: [],
    };
    expect(memberActions(suspended, snapshot)).toMatchObject({
      canReactivate: true,
      canSuspend: false,
    });
  });

  it("converte a resposta do servidor sem quebrar com campos faltando", () => {
    const snapshot = mapSnapshot({
      members: [{ membershipId: "m1", status: "WHATEVER", roles: [{ code: "SELLER" }] }],
    });
    expect(snapshot.members[0]).toMatchObject({ status: "ENDED", fullName: "Sem nome" });
    expect(snapshot.invitations).toEqual([]);
    expect(snapshot.roles).toEqual([]);
  });
});

describe("troca de senha só pelo link do e-mail", () => {
  const now = Date.UTC(2026, 9, 17, 12, 0, 0);
  function token(amr: unknown) {
    const encode = (value: unknown) =>
      btoa(JSON.stringify(value)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    return `${encode({ alg: "none" })}.${encode({ sub: "u1", amr })}.assinatura`;
  }
  const seconds = (ms: number) => Math.floor(ms / 1000);

  it("aceita sessão aberta há pouco por convite, troca de senha ou link de entrada", () => {
    for (const method of ["invite", "recovery", "magiclink", "otp"]) {
      expect(
        sessionFromEmailLink(token([{ method, timestamp: seconds(now - 5 * 60_000) }]), now),
      ).toBe(true);
    }
  });

  it("recusa sessão aberta com senha, antiga, sem token ou com token estranho", () => {
    expect(
      sessionFromEmailLink(token([{ method: "password", timestamp: seconds(now - 60_000) }]), now),
    ).toBe(false);
    expect(
      sessionFromEmailLink(
        token([{ method: "recovery", timestamp: seconds(now - 2 * 60 * 60_000) }]),
        now,
      ),
    ).toBe(false);
    expect(sessionFromEmailLink(undefined, now)).toBe(false);
    expect(sessionFromEmailLink("sem-pontos", now)).toBe(false);
    expect(sessionFromEmailLink("a.%%%.c", now)).toBe(false);
    expect(sessionFromEmailLink(token("recovery"), now)).toBe(false);
  });
});

import { describe, expect, it } from "vitest";
import { parseTenantConfig } from "@yatta/tenant-config";
import celomarTenant from "../../../tenants/celomar-patrimonio.json";
import flowTenant from "../../../tenants/eva-flow.json";
import lutoTenant from "../../../tenants/luto-cruzeiro.json";
import {
  tenantDefaultGateway,
  tenantOffersManual,
} from "../src/components/payments/use-payment-settings";
import { demoPersonaForEmail } from "../src/lib/demo-session";

describe("gateway inicial do parceiro", () => {
  it("Celomar abre com Asaas (payments.gateway = ASAAS)", () => {
    const tenant = parseTenantConfig(celomarTenant);
    expect(tenant.payments.gateway).toBe("ASAAS");
    expect(tenantDefaultGateway(tenant)).toBe("ASAAS");
    expect(tenantOffersManual(tenant)).toBe(true);
  });

  it("Luto abre com o Asaas da própria Luto (payments.gateway = ASAAS)", () => {
    const tenant = parseTenantConfig(lutoTenant);
    expect(tenant.payments.gateway).toBe("ASAAS");
    expect(tenantDefaultGateway(tenant)).toBe("ASAAS");
  });

  it("sem a integração alternativa ligada, o padrão genérico é Asaas", () => {
    const tenant = parseTenantConfig(flowTenant);
    expect(tenantOffersManual(tenant)).toBe(false);
    expect(tenantDefaultGateway(tenant)).toBe("ASAAS");
    expect(tenantDefaultGateway({})).toBe("ASAAS");
  });
});

describe("perfil do login de demonstração", () => {
  it("só o e-mail da equipe Yatta vira perfil interno", () => {
    expect(demoPersonaForEmail("demo@yatta.com.br")).toBe("partner");
    expect(demoPersonaForEmail(" Equipe@Yatta.com.br ")).toBe("staff");
    expect(demoPersonaForEmail("ana@yattatecnologia.com")).toBe("staff");
    expect(demoPersonaForEmail("financeiro@celomar.com.br")).toBe("partner");
  });
});

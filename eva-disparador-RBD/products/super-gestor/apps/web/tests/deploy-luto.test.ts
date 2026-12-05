import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

function read(relative: string): string {
  return readFileSync(new URL(relative, import.meta.url), "utf8");
}

function withoutComments(text: string): string {
  return text.replace(/#.*$/gm, "");
}

/**
 * Publicação da Luto (Cruzeiro Life) em modo real: banco de verdade, sem mock,
 * sem mapas de código e com cabeçalhos de segurança. Ver
 * docs/48_CRUZEIRO_LIFE_AMBIENTES.md.
 */
describe("publicação da Luto em modo real", () => {
  it("nginx.real.conf não usa o mock-api e manda os cabeçalhos de segurança", () => {
    const conf = withoutComments(read("../nginx.real.conf"));
    expect(conf).not.toMatch(/mock-api|proxy_pass/);
    expect(conf).toContain("Strict-Transport-Security");
    expect(conf).toContain("Content-Security-Policy");
    expect(conf).toContain("X-Content-Type-Options nosniff");
    expect(conf).toContain("Referrer-Policy");
    expect(conf).toMatch(/connect-src 'self' __SUPABASE_ORIGIN__ __SUPABASE_WS_ORIGIN__/);
    expect(conf).toMatch(/location ~\* \\\.map\$ \{\s*return 404;/);
    expect(conf).toContain("return 302 /segunda-via");
    expect(conf).toContain("return 302 /onboarding");
  });

  it("nginx.real.conf não usa add_header dentro de location (anularia os cabeçalhos)", () => {
    const conf = withoutComments(read("../nginx.real.conf"));
    const locations = conf.split(/\n\s*location /).slice(1);
    expect(locations.length).toBeGreaterThan(0);
    for (const block of locations) expect(block).not.toContain("add_header");
  });

  it("o Dockerfile genérico força modo real, tira os .map e usa o nginx.real.conf", () => {
    const dockerfile = read("../../../deploy/web-tenant.Dockerfile");
    expect(dockerfile).toContain("ENV VITE_USE_MOCKS=false");
    expect(dockerfile).not.toMatch(/ARG VITE_USE_MOCKS/);
    expect(dockerfile).toContain("ENV VITE_SOURCEMAP=false");
    expect(dockerfile).toContain("find apps/web/dist -name '*.map' -delete");
    expect(dockerfile).toContain('pnpm tenant:validate -- --config "$TENANT_CONFIG_PATH"');
    expect(dockerfile).toContain("apps/web/nginx.real.conf");
    expect(dockerfile).not.toContain("nginx.mock-api.conf");
  });

  it("o compose da Luto usa o Dockerfile genérico, sem mock-api", () => {
    const compose = read("../../../deploy/docker-compose.luto.yml");
    expect(compose).toContain("dockerfile: deploy/web-tenant.Dockerfile");
    expect(compose).toContain("tenants/luto-cruzeiro.json");
    expect(compose).toContain("CRUZEIRO_LIFE");
    expect(withoutComments(compose)).not.toContain("mock-api");
    const example = read("../../../deploy/.env.luto-test.example");
    expect(example).toMatch(/^VITE_USE_MOCKS=false$/m);
    expect(example).toMatch(/^LUTO_HOST=luto-teste\.yattatecnologia\.com$/m);
    expect(example).toMatch(/^VITE_TENANT_SLUG=luto-cruzeiro$/m);
  });

  it("os mapas de código ficam desligados por padrão no build", () => {
    const vite = read("../vite.config.ts");
    expect(vite).not.toMatch(/sourcemap:\s*true/);
    expect(vite).toContain('VITE_SOURCEMAP) === "true"');
    expect(read("../Dockerfile")).toContain("ARG VITE_SOURCEMAP=false");
  });

  it("o piloto de demonstração não usa o domínio do EVA Flow", () => {
    const pilot = withoutComments(read("../../../deploy/docker-compose.pilot.yml"));
    expect(pilot).not.toContain("evaflow.yattatecnologia.com");
    expect(pilot).toContain("PILOT_HOST");
    expect(withoutComments(read("../../../deploy/.env.pilot.example"))).not.toContain(
      "evaflow.yattatecnologia.com",
    );
  });
});

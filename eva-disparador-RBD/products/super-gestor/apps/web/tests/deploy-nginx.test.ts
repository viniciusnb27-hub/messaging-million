import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

function read(relative: string): string {
  return readFileSync(new URL(relative, import.meta.url), "utf8");
}

/**
 * O nginx padrão do front não pode depender do serviço mock-api: o EVA Flow e o
 * Celomar sobem só com o container web. Só os composes que sobem o mock-api
 * usam a versão com proxy (nginx.mock-api.conf).
 */
describe("nginx do front", () => {
  it("nginx.conf não aponta para o mock-api", () => {
    const directives = read("../nginx.conf").replace(/#.*$/gm, "");
    expect(directives).not.toMatch(/mock-api|proxy_pass/);
    expect(read("../nginx.mock-api.conf")).toContain("proxy_pass http://mock-api:8787");
  });

  it("os Dockerfiles do front usam nginx.conf por padrão", () => {
    const dockerfile = read("../Dockerfile");
    expect(dockerfile).toContain("ARG NGINX_CONF=apps/web/nginx.conf");
    expect(dockerfile).toContain("COPY ${NGINX_CONF} /etc/nginx/conf.d/default.conf");
    expect(read("../../../deploy/web-celomar.Dockerfile")).toContain(
      "COPY apps/web/nginx.conf /etc/nginx/conf.d/default.conf",
    );
  });

  it("só os composes com mock-api usam o nginx com proxy", () => {
    for (const file of [
      "../../../docker-compose.yml",
      "../../../deploy/docker-compose.pilot.yml",
    ]) {
      const compose = read(file);
      expect(compose).toContain("mock-api:");
      expect(compose).toContain("NGINX_CONF: apps/web/nginx.mock-api.conf");
    }
    for (const file of [
      "../../../deploy/docker-compose.flow.yml",
      "../../../deploy/docker-compose.celomar.yml",
    ]) {
      const compose = read(file);
      expect(compose).not.toContain("mock-api");
      expect(compose).not.toContain("nginx.mock-api.conf");
    }
  });
});

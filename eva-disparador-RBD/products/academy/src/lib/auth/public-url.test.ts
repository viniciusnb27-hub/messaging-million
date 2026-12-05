import { afterEach, describe, expect, it } from "vitest";
import { academyPublicUrl } from "./public-url";

describe("academyPublicUrl", () => {
  afterEach(() => {
    delete process.env.ACADEMY_PUBLIC_URL;
  });
  it("usa o padrao de producao, nunca 0.0.0.0", () => {
    expect(academyPublicUrl("/app").href).toBe("https://academy.yattatecnologia.com/app");
  });
  it("respeita ACADEMY_PUBLIC_URL e barra final", () => {
    process.env.ACADEMY_PUBLIC_URL = "https://academy.exemplo.test/";
    expect(academyPublicUrl("/login").href).toBe("https://academy.exemplo.test/login");
  });
});

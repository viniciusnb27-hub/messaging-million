import { describe, expect, it } from "vitest";
import { alertText, decideProbe } from "../../scripts/lib/video-consult-probe-decision.mjs";

const ok = (step) => ({ step, ok: true });

describe("teste diário da consulta por vídeo", () => {
  it("sem paciente de teste não alerta", () => {
    const d = decideProbe({ configured: false, results: [] });
    expect(d).toMatchObject({ status: "nao_configurado", alert: false, exitCode: 3 });
  });
  it("tudo certo", () => {
    const d = decideProbe({ configured: true, results: [ok("entrar"), ok("fila"), ok("sala")] });
    expect(d).toMatchObject({ status: "ok", alert: false, exitCode: 0 });
  });
  it("falha na fila alerta com a etapa", () => {
    const d = decideProbe({
      configured: true,
      results: [ok("entrar"), { step: "fila", ok: false }],
    });
    expect(d).toMatchObject({ status: "falhou", failedStep: "fila", alert: true, exitCode: 1 });
    expect(d.message).toContain("fila");
  });
  it("etapa que nem rodou conta como falha", () => {
    const d = decideProbe({ configured: true, results: [ok("entrar"), ok("fila")] });
    expect(d.failedStep).toBe("sala");
  });
  it("recuperação avisa e não traz dado pessoal", () => {
    const d = decideProbe({
      configured: true,
      results: [ok("entrar"), ok("fila"), ok("sala")],
      previousStatus: "falhou",
    });
    expect(d.alert).toBe(true);
    expect(alertText(d, new Date("2026-10-27T12:00:00Z"))).toMatch(/voltou a funcionar/);
  });
});

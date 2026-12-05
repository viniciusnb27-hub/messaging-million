import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  alertText,
  parseAlertCycle,
  runSystemHealthAlert,
  type SystemHealthAlertDependencies,
} from "../../supabase/functions/_shared/system-health-alert";

const critical = {
  key: "asaas_webhook:5xx",
  status: "critical",
  label: "Webhook do Asaas respondendo erro (5xx) na última hora",
  since: "2026-10-24T20:00:00Z",
};

function deps(
  cycle: unknown,
  env: Record<string, string> = {},
  allowed = true,
): SystemHealthAlertDependencies & {
  sendWhatsApp: ReturnType<typeof vi.fn>;
  sendEmail: ReturnType<typeof vi.fn>;
  log: ReturnType<typeof vi.fn>;
} {
  return {
    runCycle: async () => parseAlertCycle(cycle),
    effectAllowed: vi.fn(async () => allowed),
    env: (name: string) => env[name],
    sendWhatsApp: vi.fn(async () => undefined),
    sendEmail: vi.fn(async () => undefined),
    log: vi.fn(),
  };
}

const configured = {
  EVA_PUBLIC_APP_URL: "https://crm.yattatecnologia.com/",
  EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_DEVICE_ID: "0f8fad5b-d9cb-469f-a165-70867728950e",
  EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_TO: "+55 41 99999-8888",
  EVA_SYSTEM_HEALTH_ALERT_EMAIL_TO: "dono@example.test",
  EVA_SYSTEM_HEALTH_ALERT_EMAIL_FROM: "EVA <alertas@example.test>",
};

describe("owner system-health alert", () => {
  it("sends nothing while the database flag is off, even if the cycle lists items", async () => {
    const d = deps(
      { enabled: false, channels: ["whatsapp", "email"], critical: [critical], notify: [critical] },
      configured,
    );
    const result = await runSystemHealthAlert(d);
    expect(result).toMatchObject({ enabled: false, notified: 0, externalEffects: false });
    expect(d.sendWhatsApp).not.toHaveBeenCalled();
    expect(d.sendEmail).not.toHaveBeenCalled();
    expect(d.effectAllowed).not.toHaveBeenCalled();
  });

  it("respects the external-effect gate per channel", async () => {
    const d = deps(
      { enabled: true, channels: ["whatsapp", "email"], critical: [critical], notify: [critical] },
      configured,
      false,
    );
    const result = await runSystemHealthAlert(d);
    expect(result.externalEffects).toBe(false);
    expect(result.channels.map((c) => c.reason)).toEqual([
      "external_effect_disabled",
      "external_effect_disabled",
    ]);
    expect(d.sendWhatsApp).not.toHaveBeenCalled();
  });

  it("skips a channel whose owner destination is not configured", async () => {
    const d = deps({ enabled: true, channels: ["whatsapp"], notify: [critical] }, {});
    const result = await runSystemHealthAlert(d);
    expect(result.channels).toEqual([
      { channel: "whatsapp", outcome: "skipped", reason: "whatsapp_destination_unconfigured" },
    ]);
  });

  it("notifies the owner on both channels with label, time and panel link only", async () => {
    const d = deps(
      {
        enabled: true,
        channels: ["whatsapp", "email"],
        critical: [critical],
        notify: [critical, { key: "chips:none_connected", status: "recovered", label: "Chips" }],
      },
      configured,
    );
    const result = await runSystemHealthAlert(d);
    expect(result).toMatchObject({ enabled: true, notified: 2, externalEffects: true });
    const whatsapp = d.sendWhatsApp.mock.calls[0][0];
    expect(whatsapp).toMatchObject({
      deviceId: configured.EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_DEVICE_ID,
      to: "5541999998888",
    });
    expect(whatsapp.text).toContain("CRÍTICO: Webhook do Asaas");
    expect(whatsapp.text).toContain("Normalizado: Chips");
    expect(whatsapp.text).toContain("https://crm.yattatecnologia.com/sistema/saude");
    expect(d.sendEmail.mock.calls[0][0]).toMatchObject({
      to: "dono@example.test",
      subject: "EVA: item crítico na saúde dos sistemas",
    });
  });

  it("reports a failed channel without throwing", async () => {
    const d = deps({ enabled: true, channels: ["whatsapp"], notify: [critical] }, configured);
    d.sendWhatsApp.mockRejectedValueOnce(Object.assign(new Error("x"), { code: "provider_down" }));
    const result = await runSystemHealthAlert(d);
    expect(result.channels).toEqual([
      { channel: "whatsapp", outcome: "failed", reason: "provider_down" },
    ]);
    expect(d.log).toHaveBeenCalledWith("system_health_alert_failed", {
      channel: "whatsapp",
      reason_code: "provider_down",
    });
  });

  it("drops malformed notifications", () => {
    expect(
      parseAlertCycle({
        enabled: true,
        channels: ["whatsapp", "sms"],
        notify: [{ key: "Bad Key", status: "critical", label: "x" }, critical],
      }),
    ).toMatchObject({ channels: ["whatsapp"], notify: [{ key: "asaas_webhook:5xx" }] });
    expect(alertText([], null)).toBe("EVA · saúde dos sistemas");
  });

  it("is wired off by default in the scheduler and inventory", async () => {
    const scheduler = await readFile(resolve(process.cwd(), "scripts/eva-scheduler.mjs"), "utf8");
    expect(scheduler).toContain('env.EVA_SYSTEM_HEALTH_ALERT_ENABLED === "true"');
    const inventory = JSON.parse(
      await readFile(resolve(process.cwd(), "supabase/functions/inventory.json"), "utf8"),
    );
    expect(inventory.functions["eva-system-health-alert"].auth_mode).toBe("internal_secret");
  });

  it("alerta de chips usa título, painel e chave próprios e respeita a flag", async () => {
    const chip = {
      key: "chip_down:abc",
      status: "critical",
      label: 'Chip "Chip01" caiu (desconectado ou pausado)',
      since: "2026-10-27T12:00:00Z",
    };
    const on = deps(
      { enabled: true, channels: ["whatsapp"], critical: [chip], notify: [chip] },
      {
        EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_DEVICE_ID: "11111111-1111-4111-8111-111111111111",
        EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_TO: "5541999990000",
        EVA_PUBLIC_APP_URL: "https://eva.example.com",
      },
    );
    await runSystemHealthAlert(on, {
      title: "EVA · chips",
      panelPath: "/devices",
      keyPrefix: "eva-chips",
    });
    const text = on.sendWhatsApp.mock.calls[0][0].text as string;
    expect(text.split("\n")[0]).toBe("EVA · chips");
    expect(text).toContain("Painel: https://eva.example.com/devices");
    expect(alertText([], null, { title: "X" })).toBe("X");

    const off = deps({ enabled: false, channels: ["whatsapp"], critical: [], notify: [] });
    const result = await runSystemHealthAlert(off, { title: "EVA · chips" });
    expect(result.notified).toBe(0);
    expect(off.sendWhatsApp).not.toHaveBeenCalled();
  });
});

import { describe, expect, it } from "vitest";
import {
  blastBackoffSeconds,
  eligibleBlastDevices,
  renderBlastMessage,
  type BlastPoolDevice,
} from "../../workers/eva-queue/src/blast-domain";

const device = (overrides: Partial<BlastPoolDevice> = {}): BlastPoolDevice => ({
  id: "device-1",
  user_id: "user-1",
  provider: "uazapi",
  instance_name: "instance-1",
  status: "connected",
  health_score: 1,
  weight: 1,
  daily_limit: 200,
  sent_today: 0,
  circuit_open_until: null,
  api_url: "https://provider.example",
  api_token: null,
  admin_token: null,
  instance_token: "test",
  ...overrides,
});

describe("EVA V11 blast domain", () => {
  it("keeps retry backoff bounded", () => {
    expect(blastBackoffSeconds(1)).toBe(30);
    expect(blastBackoffSeconds(10)).toBeLessThanOrEqual(900);
  });

  it("renders existing campaign placeholders", () => {
    const result = renderBlastMessage(
      {
        first_prospecting_message: "Oi {{nome_contato}}, sou {{nome_agente}} da {{empresa}}",
        prospecting_messages: [],
        agent_persona_name: "Eva",
        company_name: "Mobi",
      },
      { name: "Ana" },
    );
    expect(result?.text).toBe("Oi Ana, sou Eva da Mobi");
  });

  it("excludes exhausted disconnected and circuit-open devices", () => {
    const future = new Date(Date.now() + 60_000).toISOString();
    expect(
      eligibleBlastDevices([
        device(),
        device({ id: "full", sent_today: 200 }),
        device({ id: "down", status: "disconnected" }),
        device({ id: "circuit", circuit_open_until: future }),
      ]).map((item) => item.id),
    ).toEqual(["device-1"]);
  });
});

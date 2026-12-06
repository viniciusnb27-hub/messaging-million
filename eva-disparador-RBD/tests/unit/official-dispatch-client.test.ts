import { describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/rpc", () => ({ evaRpc: vi.fn() }));

const client = await import("@/lib/eva/campaigns/official-dispatch-client");

const template = {
  id: "t1",
  name: "oferta",
  language: "pt_BR",
  category: "MARKETING",
  wabaId: "200000001",
  bodyPreview: "Oi {{1}}",
  variablesCount: 1,
};
const number = {
  deviceId: "d1",
  name: "Oficial 1",
  wabaId: "200000001",
  displayPhoneNumber: "+55 11 4000-0001",
  bmKey: "yatta",
  qualityRating: "GREEN",
  messagingLimitTier: "TIER_1K",
};

describe("official dispatch client", () => {
  it("normalizes a partial answer without breaking the screen", () => {
    expect(client.normalizeOfficialOptions(null)).toMatchObject({
      channel: "uazapi",
      enabled: false,
      templates: [],
      numbers: [],
      variables: [],
    });
    expect(
      client.normalizeOfficialOptions({ variables: [{ source: "cpf", fallback: "x" }] }).variables,
    ).toEqual([]);
  });

  it("fits the variables to the template", () => {
    expect(client.fitVariables([], 2)).toHaveLength(2);
    expect(
      client.fitVariables(
        [
          { source: "fixed", value: "a" },
          { source: "fixed", value: "b" },
        ],
        1,
      ),
    ).toEqual([{ source: "fixed", value: "a" }]);
  });

  it("explains what is missing before saving", () => {
    const base = {
      template,
      variables: [{ source: "primeiro_nome" as const, fallback: "tudo bem" }],
      numbers: [number],
      selectedDeviceIds: [],
    };
    expect(client.officialConfigProblem(base)).toBeNull();
    expect(client.officialConfigProblem({ ...base, template: null })).toMatch(/template/);
    expect(
      client.officialConfigProblem({
        ...base,
        variables: [{ source: "primeiro_nome", fallback: " " }],
      }),
    ).toMatch(/variável/);
    expect(
      client.officialConfigProblem({ ...base, numbers: [{ ...number, bmKey: null }] }),
    ).toMatch(/Nenhum número/);
    expect(client.officialConfigProblem({ ...base, selectedDeviceIds: ["other"] })).toMatch(
      /não serve/,
    );
  });

  it("translates database errors to Portuguese", () => {
    expect(client.officialDispatchErrorMessage({ message: "campaign_must_be_stopped" })).toBe(
      "Pause a campanha antes de mudar o canal.",
    );
  });
});

// F50-P: rota pública da proposta, host do paciente, mensagem e caminho da Eva.
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  createPatientPublicProposalResponse,
  resetPatientPublicProposalRateLimit,
} from "@/lib/patient-public-proposal-server";
import { isEvaPatientAppPath, patientHostRequestDecision } from "@/lib/patient-host";
import { parsePatientProposalView, proposalTokenFromPath } from "@/lib/patient-proposal";
import { proposalMessageWithLink } from "@/lib/eva/seller-proposal-link";
import {
  evaProposalMessage,
  evaProposalPlanCode,
  evaProposalReply,
} from "../../supabase/functions/_shared/eva-proposal-send.ts";

const HOST = "app.mobimedical.com.br";
const TOKEN = "x".repeat(43);
const env = {
  SUPABASE_URL: "https://db.invalid",
  SUPABASE_SERVICE_ROLE_KEY: "service-key-test-only",
  EVA_PATIENT_HOST: HOST,
  EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip",
};
const req = (body: unknown, headers: Record<string, string> = {}, method = "POST") =>
  new Request(`https://${HOST}/api/patient-public/proposal`, {
    method,
    headers: { host: HOST, "x-real-ip": "203.0.113.7", ...headers },
    ...(method === "POST" ? { body: JSON.stringify(body) } : {}),
  });

beforeEach(() => resetPatientPublicProposalRateLimit());

describe("rota pública da proposta", () => {
  it("só no host do paciente, só POST, token no corpo e chave de serviço no servidor", async () => {
    const fetchImpl = vi.fn(async () => Response.json({ state: "NOT_FOUND" }));
    expect(
      (
        await createPatientPublicProposalResponse(req({ token: TOKEN }, { host: "eva.invalid" }), {
          env,
          fetchImpl,
        })
      ).status,
    ).toBe(404);
    expect(
      (await createPatientPublicProposalResponse(req(null, {}, "GET"), { env, fetchImpl })).status,
    ).toBe(405);
    expect(
      (await createPatientPublicProposalResponse(req({ token: "curto" }), { env, fetchImpl }))
        .status,
    ).toBe(404);
    expect(fetchImpl).not.toHaveBeenCalled();
    await createPatientPublicProposalResponse(req({ token: TOKEN }), { env, fetchImpl });
    expect(fetchImpl).toHaveBeenCalledWith(
      "https://db.invalid/rest/v1/rpc/eva_sales_proposal_link_view",
      expect.objectContaining({ body: JSON.stringify({ p_token: TOKEN }) }),
    );
  });

  it("limita por IP", async () => {
    const fetchImpl = vi.fn(async () => Response.json({ state: "NOT_FOUND" }));
    const statuses: number[] = [];
    for (let i = 0; i < 31; i++)
      statuses.push(
        (
          await createPatientPublicProposalResponse(req({ token: TOKEN }), {
            env,
            fetchImpl,
            now: () => 1,
          })
        ).status,
      );
    expect(statuses.at(-1)).toBe(429);
    expect(statuses.slice(0, 30).every((status) => status === 404)).toBe(true);
  });

  it("resposta fora do formato não chega ao navegador", async () => {
    const fetchImpl = vi.fn(async () =>
      Response.json({ state: "OPEN", content: { cpf: "52998224725" } }),
    );
    const response = await createPatientPublicProposalResponse(req({ token: TOKEN }), {
      env,
      fetchImpl,
    });
    expect(response.status).toBe(503);
    expect(await response.text()).not.toContain("52998224725");
  });

  it("o host do paciente libera só /proposta/<token> e as duas APIs novas", () => {
    expect(isEvaPatientAppPath(`/proposta/${TOKEN}`)).toBe(true);
    expect(isEvaPatientAppPath("/proposta/abc")).toBe(false);
    expect(isEvaPatientAppPath(`/proposta/${TOKEN}/x`)).toBe(false);
    expect(patientHostRequestDecision(HOST, "/api/patient-public/proposal", HOST)).toBe("allow");
    expect(patientHostRequestDecision(HOST, "/api/patient-auth/proposal/accept", HOST)).toBe(
      "allow",
    );
    expect(proposalTokenFromPath(`/proposta/${TOKEN}`)).toBe(TOKEN);
    expect(parsePatientProposalView({ state: "NOT_FOUND", content: { x: 1 } })).toEqual({
      state: "NOT_FOUND",
    });
  });

  it("o aceite no servidor do portal manda user-agent e digest do IP, nunca o valor do navegador", async () => {
    const src = await readFile(resolve(process.cwd(), "src/lib/patient-auth-server.ts"), "utf8");
    const block = src.slice(
      src.indexOf('path === "/proposal/accept"'),
      src.indexOf('path === "/terms/accept" ||'),
    );
    expect(block).toContain("eva_patient_proposal_link_accept");
    expect(block).toContain('digest("proposal-ip", ip)');
    expect(block).toContain('request.headers.get("user-agent")');
    expect(block).toContain("loadSession()");
    expect(block).not.toContain("amount");
  });
});

describe("mensagem e caminho da Eva", () => {
  it("troca {{link}} pelo link do portal", () => {
    expect(proposalMessageWithLink("Veja: {{link}}", "https://h/proposta/t")).toBe(
      "Veja: https://h/proposta/t",
    );
    expect(
      evaProposalMessage("Veja: {{link}}", `/proposta/${TOKEN}`, "https://app.mobimedical.com.br"),
    ).toBe(`Veja: https://app.mobimedical.com.br/proposta/${TOKEN}`);
    expect(evaProposalMessage("sem link", `/proposta/${TOKEN}`, "https://h.br")).toBeNull();
    expect(evaProposalMessage("{{link}}", "/outra", "https://h.br")).toBeNull();
  });

  it("plano pelo número de vidas; empresa fica com o fluxo de hoje", () => {
    expect(evaProposalPlanCode({ vidas: "1" })).toBe("INDIVIDUAL");
    expect(evaProposalPlanCode({ vidas: "2 pessoas" })).toBe("DUAL");
    expect(evaProposalPlanCode({ vidas: "3" })).toBe("FAMILY");
    expect(evaProposalPlanCode({ vidas: "8" })).toBeNull();
    expect(evaProposalPlanCode({ tipo_cliente: "empresa", vidas: "2" })).toBeNull();
  });

  it("a Eva usa a mesma RPC da vendedora e, com a flag desligada, não muda nada", async () => {
    const rpc = vi.fn(async () => ({ data: { enabled: false }, error: null }));
    expect(
      await evaProposalReply(rpc, {
        empresaId: "e",
        conversationId: "c",
        leadData: { vidas: "1", cpf: "529.982.247-25" },
        origin: "https://app.mobimedical.com.br",
      }),
    ).toBeNull();
    expect(rpc).toHaveBeenCalledWith("eva_sales_proposal_send", {
      p_empresa_id: "e",
      p_input: { conversationId: "c", planCode: "INDIVIDUAL", holderCpf: "52998224725" },
    });
    rpc.mockResolvedValueOnce({
      data: {
        enabled: true,
        ready: true,
        path: `/proposta/${TOKEN}`,
        messageTemplate: "Oi! {{link}}",
      },
      error: null,
    });
    expect(
      await evaProposalReply(rpc, {
        empresaId: "e",
        conversationId: "c",
        leadData: {},
        origin: "https://h.br",
      }),
    ).toBe(`Oi! https://h.br/proposta/${TOKEN}`);
  });

  it("process-message e worker chamam o caminho único", async () => {
    const pm = await readFile(
      resolve(process.cwd(), "supabase/functions/process-message/index.ts"),
      "utf8",
    );
    expect(pm).toContain("evaProposalReply(");
    expect(pm).toContain("if (proposalReply) {");
    expect(pm.indexOf("evaProposalReply(")).toBeLessThan(
      pm.indexOf("issueWhatsAppPortalHandoffLink("),
    );
    const worker = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-whatsapp-avisos/index.ts"),
      "utf8",
    );
    expect(worker).toContain("eva_sales_proposal_deliveries_claim");
    expect(worker).toContain('transactional: { reason: "flow_crm", origin: "sistema" }');
    const seller = await readFile(
      resolve(process.cwd(), "src/lib/eva/seller-proposal-link.ts"),
      "utf8",
    );
    expect(seller).toContain('"eva_sales_proposal_send"');
  });
});

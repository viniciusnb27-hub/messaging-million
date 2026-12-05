import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn() } }));
import {
  describeCaptured,
  describePayment,
  proposalSentMessage,
  roleLabel,
  type HandoffBrief,
} from "@/lib/eva/seller-handoff-client";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const proposal = (
  status: HandoffBrief["proposal"] extends infer P ? (P extends null ? never : P)["status"] : never,
  billingMode: "PREPAID" | "POSTPAID" = "PREPAID",
) => ({
  proposalId: "p1",
  status,
  validUntil: "2026-10-27",
  monthlyAmountCents: 24_900,
  billingMode,
  lives: 10,
});

describe("handoff brief wording", () => {
  it("summarises what the AI captured, documents masked", () => {
    expect(
      describeCaptured({
        vidas: "12",
        tipoCliente: "empresa",
        nome: "Maria",
        email: "maria@x.com",
        cpfMasked: null,
        cnpjMasked: "12.***.***/****-01",
        empresa: "Padaria Sol",
      }),
    ).toEqual(["Empresa", "12 vidas", "Padaria Sol", "CNPJ 12.***.***/****-01", "maria@x.com"]);
    expect(
      describeCaptured({
        vidas: "1",
        tipoCliente: "pf",
        nome: null,
        email: null,
        cpfMasked: "***.456.***-01",
        cnpjMasked: null,
        empresa: null,
      }),
    ).toEqual(["Pessoa física / MEI", "1 vida", "CPF ***.456.***-01"]);
    expect(describeCaptured(null)).toEqual([]);
  });

  it("tells the seller where the money is without opening Finance", () => {
    expect(describePayment({ proposal: null, payment: null }).label).toBe("Sem proposta ainda");
    expect(describePayment({ proposal: proposal("SENT"), payment: null })).toEqual({
      label: "Proposta enviada: aguardando o cliente aceitar no portal",
      tone: "warning",
    });
    expect(describePayment({ proposal: proposal("EXPIRED"), payment: null }).tone).toBe("danger");
    expect(
      describePayment({
        proposal: proposal("ACCEPTED"),
        payment: {
          contractStatus: "active",
          firstInstallmentStatus: "paid",
          firstInstallmentDueDate: "2026-10-20",
          paidInstallments: 1,
        },
      }),
    ).toEqual({ label: "Pago: contrato ativo", tone: "success" });
    expect(
      describePayment({
        proposal: proposal("ACCEPTED", "POSTPAID"),
        payment: {
          contractStatus: "active",
          firstInstallmentStatus: null,
          firstInstallmentDueDate: null,
          paidInstallments: 0,
        },
      }).label,
    ).toBe("Aceita: fatura mensal a emitir");
    expect(
      describePayment({
        proposal: proposal("ACCEPTED"),
        payment: {
          contractStatus: "active",
          firstInstallmentStatus: "overdue",
          firstInstallmentDueDate: "2026-10-20",
          paidInstallments: 0,
        },
      }).tone,
    ).toBe("danger");
  });

  it("writes the WhatsApp notice in plain Portuguese, portal only, no link to pay", () => {
    const text = proposalSentMessage("Maria Souza", "2026-10-27");
    expect(text.startsWith("Oi, Maria!")).toBe(true);
    expect(text).toContain("app.mobimedical.com.br");
    expect(text).toContain("Financeiro");
    expect(text).toContain("vale até 27/10/2026");
    expect(text).not.toMatch(/https?:\/\/|pix|boleto/i);
    expect(proposalSentMessage(null, null).startsWith("Oi!")).toBe(true);
    expect(roleLabel("user")).toBe("Cliente");
    expect(roleLabel("assistant")).toBe("IA");
  });
});

describe("handoff brief source contracts", () => {
  const sql = read("supabase/migrations/20261020000400_eva_seller_handoff_brief.sql");
  const section = read("src/components/crm/lead-tabs/SellerProposalSection.tsx");
  const card = read("src/components/eva/SellerNewTransfersCard.tsx");

  it("the brief RPC reuses the proposal authorization, masks documents and writes nothing", () => {
    expect(sql).toContain("private.eva_sales_proposal_actor_lead(p_empresa_id, v_lead_id)");
    expect(sql).toContain("cardinality(p_lead_ids) > 20");
    expect(sql).toContain("'cpfMasked'");
    expect(sql).toContain("'cnpjMasked'");
    expect(sql).not.toMatch(/\bupdate public\.|\binsert into public\.|\bdelete from/);
    expect(sql).toContain(
      "revoke all on function public.eva_seller_handoff_briefs(uuid, uuid[]) from public, anon, service_role;",
    );
    expect(sql).toContain(
      "grant execute on function public.eva_seller_handoff_briefs(uuid, uuid[]) to authenticated;",
    );
  });

  it("the seller's notice goes through send-message, idempotent per proposal, and never blocks the save", () => {
    expect(section).toContain('supabase.functions.invoke("send-message"');
    expect(section).toContain("idempotency_key: `proposal-sent:${proposalId}`");
    expect(section).toContain(
      "if (send) await notifyCustomer(saved.proposalId, saved.validUntil);",
    );
    expect(section).toContain("describeSendMessageError(sendError)");
    expect(section).not.toMatch(/sendText|UAZAPI|api_url/);
  });

  it("Meu Dia shows the brief next to each transferred lead", () => {
    expect(card).toContain("fetchHandoffBriefs(");
    expect(card).toContain("describeCaptured(briefOf(item.id)?.captured)");
    expect(card).toContain("lastCustomerMessage");
  });
});

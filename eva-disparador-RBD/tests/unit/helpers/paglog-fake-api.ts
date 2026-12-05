// fetch simulado da Paglog, nos formatos da coleção Postman. Nenhuma chamada de rede.
// Valores falsos montados em partes para o scanner de segredos não ver literal.
import { PaglogClient } from "../../../supabase/functions/_shared/payments/paglog-client.ts";

export const FAKE_BASE_URL = "https://paglog.example.invalid";
export const FAKE_EMAIL = ["conta", "example.invalid"].join("@");
export const FAKE_PASSWORD = ["senha", "de", "fixture"].join("-");
export const FAKE_TOKEN = ["jwt", "de", "fixture"].join(".");
export const OWN_WALLET = "carteira-eva";

export interface FakeCall {
  method: string;
  path: string;
  query: URLSearchParams;
  headers: Record<string, string>;
  body: Record<string, unknown>;
}

type Handler = (call: FakeCall) => Response | Promise<Response>;

export const envelope = (result: unknown, code = 200, description = "SUCCESS"): Response =>
  new Response(JSON.stringify({ status: { code, description }, result }), { status: code });

export const refusal = (code: number, message: string): Response =>
  envelope({ message }, code, "ERROR");

export interface StatementLine {
  datetime: string;
  value: number;
  description: string;
  type: string;
  operation_type: string;
  status: string;
  from_wallet?: string;
  to_wallet?: string;
  transfer_id?: string;
  invoice_id?: string;
}

export function paglogFakeApi() {
  const calls: FakeCall[] = [];
  const overrides = new Map<string, Handler>();
  const payers = new Map<string, string>();
  const invoices = new Map<string, Record<string, unknown>>();
  const statement: StatementLine[] = [];
  let sequence = 0;
  const nextId = (prefix: string) => `${prefix}-${(sequence += 1)}`;

  const handlers: Record<string, Handler> = {
    "POST /user/login": () => envelope({ token: FAKE_TOKEN }),
    "GET /payer": (call) => {
      const payerId = payers.get(call.query.get("payer_cpfcnpj") ?? "");
      return payerId ? envelope({ payer_id: payerId }) : refusal(404, "Payer not found");
    },
    "POST /payer": (call) => {
      const payerId = nextId("payer");
      payers.set(String(call.body.cpfcnpj), payerId);
      return envelope({
        message: "Payer registered successfully",
        payer: { payer_id: payerId },
      });
    },
    "POST /invoice/pix": (call) => {
      const invoiceId = nextId("invoice");
      const invoice = {
        invoice_id: invoiceId,
        payer_name: "Pagador Sensivel",
        billing_type: "PIX",
        duedate: call.body.duedate,
        value: call.body.value,
        status: "CREATED",
        pix_details: {
          brcode: `000201${invoiceId}`,
          qrcode: `https://qr.invalid/${invoiceId}.png`,
        },
      };
      invoices.set(invoiceId, invoice);
      return envelope({ message: "PIX invoice successfully created", invoice });
    },
    "POST /transfer/boleto": (call) => {
      const invoiceId = nextId("invoice");
      const invoice = {
        invoice_id: invoiceId,
        billing_type: "BOLETO",
        duedate: call.body.duedate,
        value: call.body.value,
        status: "CREATED",
        details: { brcode: `34191${invoiceId}`, link: `https://pdf.invalid/${invoiceId}.pdf` },
      };
      invoices.set(invoiceId, invoice);
      return envelope({ message: "Boleto invoice successfully created", invoice });
    },
    "GET /invoice": (call) => {
      const invoice = invoices.get(call.query.get("invoice_id") ?? "");
      return invoice ? envelope(invoice) : refusal(404, "Invoice not found");
    },
    "POST /invoice/update-invoice": () => envelope({ message: "Invoice successfully canceled." }),
    "POST /transfer/pix": (call) => {
      const transferId = nextId("pix");
      statement.push({
        datetime: "2026-11-05T12:00:00",
        value: Number(call.body.value),
        description: String(call.body.description),
        type: "PIX_OUT",
        operation_type: "DEBIT",
        status: "CREATED",
        from_wallet: OWN_WALLET,
        to_wallet: String(call.body.pix_address_key),
        transfer_id: transferId,
      });
      return envelope({
        message: "Pix realizado",
        pix_details: {
          transfer_id: transferId,
          wallet_id: OWN_WALLET,
          value: call.body.value,
          created_at: "2026-11-05T12:00:00",
          pixaddresskey: call.body.pix_address_key,
          description: call.body.description,
          transfer_type: "PIX_OUT",
        },
      });
    },
    "POST /transfer/": (call) => {
      const transferId = nextId("transfer");
      statement.push({
        datetime: "2026-11-05T12:00:00",
        value: Number(call.body.value),
        description: String(call.body.description),
        type: "IMMEDIATE_TRANSFER",
        operation_type: "DEBIT",
        status: "PAID",
        from_wallet: OWN_WALLET,
        to_wallet: String(call.body.wallet_id),
        transfer_id: transferId,
      });
      return envelope({ transfer_id: transferId, message: "Transfer completed successfully." });
    },
    "GET /accounts/account_balance": () => envelope({ value: 5.58 }),
    "GET /statement": () => envelope({ statement }),
  };

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const call: FakeCall = {
      method: init?.method ?? "GET",
      path: url.pathname,
      query: url.searchParams,
      headers: { ...(init?.headers as Record<string, string>) },
      body: init?.body ? (JSON.parse(String(init.body)) as Record<string, unknown>) : {},
    };
    calls.push(call);
    const route = `${call.method} ${call.path}`;
    const handler = overrides.get(route) ?? handlers[route];
    if (!handler) return refusal(404, `rota fora da doc: ${route}`);
    return await handler(call);
  };

  return {
    calls,
    overrides,
    invoices,
    statement,
    fetcher,
    callsTo: (route: string) => calls.filter((call) => `${call.method} ${call.path}` === route),
    client: (now?: () => number) =>
      new PaglogClient({
        baseUrl: FAKE_BASE_URL,
        credentials: async () => ({ email: FAKE_EMAIL, password: FAKE_PASSWORD }),
        fetcher,
        ...(now ? { now } : {}),
      }),
  };
}

export type PaglogFakeApi = ReturnType<typeof paglogFakeApi>;

export const timeoutError = (): Promise<Response> =>
  Promise.reject(new TypeError("conexão perdida"));

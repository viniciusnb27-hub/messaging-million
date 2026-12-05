import { describe, expect, it, vi } from "vitest";
import {
  checkWhatsAppOnSend,
  shouldCheckWhatsAppOnSend,
  whatsAppCheckDecision,
} from "../../supabase/functions/_shared/whatsapp-check-on-send";

const device = { provider: "uazapi", api_url: "chip.example.com/", instance_token: "tok" };
const phone = "5541999998888";
const reply = (body: unknown, status = 200) =>
  vi.fn(async () => new Response(JSON.stringify(body), { status }));

describe("checkWhatsAppOnSend", () => {
  it("ok quando o número está no WhatsApp; chama /chat/check com token e 1 número", async () => {
    const fetchImpl = reply([{ query: phone, isInWhatsapp: true }]);
    expect(await checkWhatsAppOnSend(device, phone, { fetchImpl })).toBe("ok");
    const [url, init] = fetchImpl.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://chip.example.com/chat/check");
    expect(init.method).toBe("POST");
    expect((init.headers as Record<string, string>).token).toBe("tok");
    expect(JSON.parse(String(init.body))).toEqual({ numbers: [phone] });
  });

  it("missing quando a UAZAPI diz que não tem WhatsApp", async () => {
    const fetchImpl = reply([{ query: phone, isInWhatsapp: false }]);
    expect(await checkWhatsAppOnSend(device, phone, { fetchImpl })).toBe("missing");
  });

  it("error em HTTP ruim, resposta inválida, item com erro ou sem o número", async () => {
    expect(await checkWhatsAppOnSend(device, phone, { fetchImpl: reply({}, 500) })).toBe("error");
    expect(
      await checkWhatsAppOnSend(device, phone, {
        fetchImpl: vi.fn(async () => new Response("não é json")),
      }),
    ).toBe("error");
    expect(
      await checkWhatsAppOnSend(device, phone, {
        fetchImpl: reply([{ query: phone, error: "x" }]),
      }),
    ).toBe("error");
    expect(
      await checkWhatsAppOnSend(device, phone, {
        fetchImpl: reply([{ query: "5511900000000", isInWhatsapp: false }]),
      }),
    ).toBe("error");
  });

  it("error na falha de rede e no timeout (aborta a requisição)", async () => {
    expect(
      await checkWhatsAppOnSend(device, phone, {
        fetchImpl: vi.fn(async () => {
          throw new Error("rede");
        }),
      }),
    ).toBe("error");
    const hanging = vi.fn(
      (_url: string, init: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init.signal?.addEventListener("abort", () => reject(new Error("abort")));
        }),
    );
    expect(
      await checkWhatsAppOnSend(device, phone, {
        fetchImpl: hanging as unknown as typeof fetch,
        timeoutMs: 20,
      }),
    ).toBe("error");
  });

  it("chip sem credencial dá error; provedor que não é UAZAPI nunca confirma sem consulta", async () => {
    const fetchImpl = reply([]);
    expect(await checkWhatsAppOnSend({ provider: "uazapi" }, phone, { fetchImpl })).toBe("error");
    expect(await checkWhatsAppOnSend({ provider: "evolution" }, phone, { fetchImpl })).toBe(
      "error",
    );
    expect(fetchImpl).not.toHaveBeenCalled();
  });
});

describe("decisão de envio", () => {
  it("só pending e error são checados; ok, missing e legado não", () => {
    expect(shouldCheckWhatsAppOnSend("pending")).toBe(true);
    expect(shouldCheckWhatsAppOnSend("error")).toBe(true);
    expect(shouldCheckWhatsAppOnSend("ok")).toBe(false);
    expect(shouldCheckWhatsAppOnSend("missing")).toBe(false);
    expect(shouldCheckWhatsAppOnSend(null)).toBe(false);
  });

  it("ok envia; missing não envia; error não envia e tenta depois", () => {
    expect(whatsAppCheckDecision("ok")).toBe("send");
    expect(whatsAppCheckDecision("missing")).toBe("skip_missing");
    expect(whatsAppCheckDecision("error")).toBe("retry_later");
  });
});

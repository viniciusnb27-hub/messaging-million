import { describe, expect, it } from "vitest";
import { composeTorre, parseTransactionalTestMode } from "@/lib/eva/torre-controle";

const sem = { erro: "sem_leitura" };

describe("torre de controle", () => {
  it("bloco sem leitura vira Sem dado, nunca verde", () => {
    const elos = composeTorre({ avisos: sem, chips: sem });
    expect(elos.find((e) => e.key === "avisos")?.status).toBe("sem_dado");
    expect(elos.find((e) => e.key === "chips")?.status).toBe("sem_dado");
    expect(composeTorre(null).every((e) => e.status === "sem_dado")).toBe(true);
  });

  it("fila parada há mais de 15 min é quebrada; recente é atenção; vazia funciona", () => {
    const st = (pendentes: number, s: number) =>
      composeTorre({ asaas_inbox: { pendentes, mais_antigo_segundos: s } }).find(
        (e) => e.key === "asaas_inbox",
      )?.status;
    expect(st(0, 0)).toBe("funciona");
    expect(st(2, 60)).toBe("atencao");
    expect(st(2, 3600)).toBe("quebrado");
  });

  it("nunca fechado e chips todos desconectados não parecem verdes", () => {
    const elos = composeTorre({
      fechamento: { fechamentos_mes: 0, controles_periodo: 0 },
      chips: { conectados: 0, desconectados: 3, membros_pool: 0 },
    });
    expect(elos.find((e) => e.key === "fechamento")?.headline).toBe("Nunca fechado");
    expect(elos.find((e) => e.key === "chips")?.status).toBe("quebrado");
  });

  it("test_mode do WhatsApp transacional", () => {
    expect(parseTransactionalTestMode({ whatsapp_transacional: { test_mode: true } })).toBe(true);
    expect(parseTransactionalTestMode({ whatsapp_transacional: { test_mode: false } })).toBe(false);
    expect(parseTransactionalTestMode({ whatsapp_transacional: sem })).toBeNull();
    expect(parseTransactionalTestMode(undefined)).toBeNull();
  });
});

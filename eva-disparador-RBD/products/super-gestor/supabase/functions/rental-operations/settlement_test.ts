import { depositCancellationNotice, withGatewayCancellationNotice } from "./settlement.ts";

function assertEquals(actual: unknown, expected: unknown, label = "value") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: expected ${e}, received ${a}.`);
}

Deno.test("close-rental warning says the Asaas deposit charge is cancelled automatically", () => {
  const other =
    "1 semana(s) posterior(es) à devolução já têm cobrança emitida ou pagamento parcial; revise e cancele no gateway se for o caso.";
  const result = withGatewayCancellationNotice({
    remainingDueCents: 0,
    warnings: [
      "2 parcela(s) de caução emitida(s) e não paga(s) foram canceladas; cancele a cobrança no gateway.",
      other,
    ],
  });
  assertEquals(result, {
    remainingDueCents: 0,
    warnings: [depositCancellationNotice("2"), other],
  });
});

Deno.test("results without warnings are returned unchanged", () => {
  assertEquals(withGatewayCancellationNotice(null), null);
  assertEquals(withGatewayCancellationNotice({ ok: true }), { ok: true });
});

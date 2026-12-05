import { intervalMinutes, nextRunAt } from "./schedule.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

const NOW = new Date("2026-10-19T12:03:20Z"); // 09:03:20 em São Paulo (UTC-3)

Deno.test("a cada N minutos: N minutos depois", () => {
  assertEquals(
    nextRunAt("*/5 * * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-19T12:08:20.000Z",
  );
  assertEquals(
    nextRunAt("*/15 * * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-19T12:18:20.000Z",
  );
  assertEquals(intervalMinutes("*/10 * * * *"), 10);
});

Deno.test("de hora em hora: próxima virada da hora", () => {
  assertEquals(
    nextRunAt("0 * * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-19T13:00:00.000Z",
  );
  assertEquals(intervalMinutes("0 * * * *"), 60);
});

Deno.test("diária: próximo horário local, sem escorregar", () => {
  // 06:00 de São Paulo ainda não passou? Já passou (são 09:03) -> amanhã 09:00Z.
  assertEquals(
    nextRunAt("0 6 * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-20T09:00:00.000Z",
  );
  // 15:00 de São Paulo ainda vem hoje -> 18:00Z.
  assertEquals(
    nextRunAt("0 15 * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-19T18:00:00.000Z",
  );
  // Rodou atrasada (06:04 local): a próxima continua às 06:00 do dia seguinte.
  const late = new Date("2026-10-19T09:04:00Z");
  assertEquals(
    nextRunAt("0 6 * * *", "America/Sao_Paulo", late).toISOString(),
    "2026-10-20T09:00:00.000Z",
  );
  assertEquals(
    nextRunAt("15 6 * * *", "America/Sao_Paulo", late).toISOString(),
    "2026-10-19T09:15:00.000Z",
  );
});

Deno.test("diária com fuso inválido ou vazio usa São Paulo", () => {
  assertEquals(
    nextRunAt("0 2 * * *", "Fuso/Inexistente", NOW).toISOString(),
    "2026-10-20T05:00:00.000Z",
  );
  assertEquals(nextRunAt("0 2 * * *", null, NOW).toISOString(), "2026-10-20T05:00:00.000Z");
});

Deno.test("expressão desconhecida: 24 horas depois", () => {
  assertEquals(
    nextRunAt("0 2 1 * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-20T12:03:20.000Z",
  );
  assertEquals(
    nextRunAt("99 99 * * *", "America/Sao_Paulo", NOW).toISOString(),
    "2026-10-20T12:03:20.000Z",
  );
  assertEquals(intervalMinutes("0 2 * * *"), 1440);
});

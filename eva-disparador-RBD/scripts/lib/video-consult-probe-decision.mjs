// Decisão pura do teste diário da consulta por vídeo: sem rede, sem navegador, fácil de testar.
// Etapas na ordem: entrar -> fila -> sala. A primeira que falha define o alerta.
export const PROBE_STEPS = ["entrar", "fila", "sala"];

const STEP_LABEL = {
  entrar: "entrar no portal",
  fila: "entrar na fila do pronto atendimento",
  sala: "abrir a sala de vídeo",
};

/** @param {{configured:boolean, results:Array<{step:string, ok:boolean, detail?:string}>, previousStatus?:string}} input */
export function decideProbe({ configured, results, previousStatus }) {
  if (!configured) {
    return {
      status: "nao_configurado",
      exitCode: 3,
      alert: false,
      message: "Teste da consulta por vídeo sem paciente de teste configurado.",
    };
  }
  const failed = PROBE_STEPS.map((step) => results.find((r) => r.step === step)).find(
    (r) => !r || !r.ok,
  );
  if (!failed) {
    return {
      status: "ok",
      exitCode: 0,
      alert: previousStatus === "falhou",
      recovered: previousStatus === "falhou",
      message: "Consulta por vídeo funcionando: entrar, fila e sala.",
    };
  }
  const step = failed?.step ?? PROBE_STEPS.find((s) => !results.some((r) => r.step === s));
  return {
    status: "falhou",
    exitCode: 1,
    // Alerta a cada falha nova; repetida seguida só avisa uma vez por dia (o chamador decide pela data).
    alert: true,
    failedStep: step,
    message: `Consulta por vídeo com problema: não deu para ${STEP_LABEL[step] ?? step}.`,
  };
}

/** Mensagem curta para o WhatsApp do dono (sem dado pessoal). */
export function alertText(decision, checkedAt) {
  const hora = checkedAt.toISOString().slice(11, 16);
  return decision.recovered
    ? `Eva: a consulta por vídeo voltou a funcionar (${hora} UTC).`
    : `Eva: ${decision.message} Verificado às ${hora} UTC.`;
}

/**
 * Cancela o pronto atendimento que o teste abriu (botões do portal: "Cancelar atendimento" e
 * "Sim, cancelar atendimento"). Idempotente: sem botão na tela (nada aberto, já encerrado) não faz
 * nada; nunca lança, para não esconder o resultado do teste.
 * @param {{getByRole:Function}} page
 * @returns {Promise<"cancelado"|"nada_a_cancelar"|"falhou">}
 */
export async function cancelOpenEmergency(page, { timeout = 5_000 } = {}) {
  try {
    const open = page.getByRole("button", { name: /^cancelar atendimento$/i }).first();
    if ((await open.count()) === 0) return "nada_a_cancelar";
    await open.click({ timeout });
    await page
      .getByRole("button", { name: /^sim, cancelar atendimento$/i })
      .first()
      .click({ timeout });
    return "cancelado";
  } catch {
    return "falhou";
  }
}

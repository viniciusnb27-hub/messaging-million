import type { WhatsAppDevice } from "./provider-adapter";

export type BlastPoolDevice = WhatsAppDevice & {
  id: string;
  user_id: string;
  provider: string;
  status: string;
  health_score: number;
  weight: number;
  daily_limit: number;
  sent_today: number;
  circuit_open_until: string | null;
};

export type BlastMessageConfig = {
  first_prospecting_message: string | null;
  prospecting_messages: unknown;
  agent_persona_name: string | null;
  company_name: string | null;
};

export type BlastRenderContact = {
  name: string | null;
};

export function blastBackoffSeconds(attemptCount: number) {
  return Math.min(15 * 60, 30 * 2 ** Math.max(0, attemptCount - 1));
}

export function renderBlastMessage(
  config: BlastMessageConfig | null | undefined,
  contact: BlastRenderContact,
  /** Aberturas próprias do segmento do contato; vazio = usa as do agente. */
  segmentMessages: string[] = [],
) {
  const agentMessages =
    Array.isArray(config?.prospecting_messages) && config.prospecting_messages.length > 0
      ? config.prospecting_messages.filter(
          (message): message is string => typeof message === "string" && Boolean(message.trim()),
        )
      : config?.first_prospecting_message
        ? [config.first_prospecting_message]
        : [];
  const messages = segmentMessages.length > 0 ? segmentMessages : agentMessages;

  if (!messages.length) return null;
  const variationIndex = Math.floor(Math.random() * messages.length);
  return {
    variationIndex,
    text: messages[variationIndex]
      .replace(/\{\{nome_contato\}\}/g, contact.name?.trim() || "")
      .replace(/\{\{nome_agente\}\}/g, config?.agent_persona_name?.trim() || "")
      .replace(/\{\{empresa\}\}/g, config?.company_name?.trim() || ""),
  };
}

export function eligibleBlastDevices(pool: BlastPoolDevice[], now = Date.now()) {
  return pool.filter(
    (device) =>
      device.status === "connected" &&
      device.sent_today < device.daily_limit &&
      (!device.circuit_open_until || new Date(device.circuit_open_until).getTime() <= now),
  );
}

export function pickWeightedBlastDevice(pool: BlastPoolDevice[]): BlastPoolDevice | null {
  const eligible = eligibleBlastDevices(pool);
  if (!eligible.length) return null;

  const weighted = eligible.map((device) => ({
    device,
    weight: Math.max(
      0.0001,
      device.weight *
        device.health_score *
        ((device.daily_limit - device.sent_today) / device.daily_limit),
    ),
  }));
  const total = weighted.reduce((sum, item) => sum + item.weight, 0);
  let cursor = Math.random() * total;
  for (const item of weighted) {
    cursor -= item.weight;
    if (cursor <= 0) return item.device;
  }
  return weighted.at(-1)?.device ?? null;
}

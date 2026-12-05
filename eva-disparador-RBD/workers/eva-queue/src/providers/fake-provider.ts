export type FakeProviderMode =
  | "success"
  | "rate_limit"
  | "timeout"
  | "unavailable"
  | "delivery_unknown"
  | "disconnected"
  | "mixed";

export type FakeProviderResult = {
  confirmed: boolean;
  messageId: string | null;
  outcome: "confirmed" | "rejected" | "unknown";
  category: "ok" | "rate_limit" | "timeout" | "unavailable" | "disconnected" | "unknown";
};

export type FakeProviderConfig = {
  mode: FakeProviderMode;
  latencyMs?: number;
  rateLimitEvery?: number;
  timeoutEvery?: number;
  unavailableEvery?: number;
  unknownEvery?: number;
};

function hit(sequence: number, every?: number) {
  return Boolean(every && every > 0 && sequence > 0 && sequence % every === 0);
}

export function createFakeProvider(config: FakeProviderConfig) {
  const latencyMs = Math.max(0, config.latencyMs ?? 0);

  return {
    async health() {
      if (config.mode === "disconnected") {
        return { status: "disconnected" as const };
      }
      return { status: "connected" as const };
    },

    async sendText(input: { sequence: number; destinationRef: string }) {
      if (latencyMs) await new Promise((resolve) => setTimeout(resolve, latencyMs));

      if (config.mode === "disconnected") {
        return {
          confirmed: false,
          messageId: null,
          outcome: "rejected",
          category: "disconnected",
        } satisfies FakeProviderResult;
      }

      const rateLimited =
        config.mode === "rate_limit" ||
        (config.mode === "mixed" && hit(input.sequence, config.rateLimitEvery ?? 37));
      if (rateLimited) {
        return {
          confirmed: false,
          messageId: null,
          outcome: "rejected",
          category: "rate_limit",
        } satisfies FakeProviderResult;
      }

      const timeout =
        config.mode === "timeout" ||
        (config.mode === "mixed" && hit(input.sequence, config.timeoutEvery ?? 101));
      if (timeout) {
        return {
          confirmed: false,
          messageId: null,
          outcome: "unknown",
          category: "timeout",
        } satisfies FakeProviderResult;
      }

      const unavailable =
        config.mode === "unavailable" ||
        (config.mode === "mixed" && hit(input.sequence, config.unavailableEvery ?? 211));
      if (unavailable) {
        return {
          confirmed: false,
          messageId: null,
          outcome: "unknown",
          category: "unavailable",
        } satisfies FakeProviderResult;
      }

      const unknown =
        config.mode === "delivery_unknown" ||
        (config.mode === "mixed" && hit(input.sequence, config.unknownEvery ?? 503));
      if (unknown) {
        return {
          confirmed: false,
          messageId: null,
          outcome: "unknown",
          category: "unknown",
        } satisfies FakeProviderResult;
      }

      return {
        confirmed: true,
        messageId: `fake-${input.sequence}-${input.destinationRef}`,
        outcome: "confirmed",
        category: "ok",
      } satisfies FakeProviderResult;
    },
  };
}

import { redactCpfCandidatesInHistory } from "./clinic-whatsapp-video-session.ts";

export type LlmMessage = { role: string; content: unknown };

export function redactLlmPayload<T extends Record<string, unknown>>(payload: T): T {
  const messages = payload.messages;
  if (!Array.isArray(messages)) return payload;
  return {
    ...payload,
    messages: redactCpfCandidatesInHistory(messages as LlmMessage[]),
  };
}

// Uma chamada de IA travada segurava o job inteiro: a conversa ficava presa em
// "processing" por 10 minutos (até o claim recuperar) e o cliente sem resposta.
// Com o limite, o erro volta em 30 s e o job tenta de novo.
export const LLM_REQUEST_TIMEOUT_MS = 30_000;

export class LlmTimeoutError extends Error {
  constructor() {
    super("LLM request timed out");
    this.name = "LlmTimeoutError";
  }
}

export async function fetchRedactedLlmPayload(
  fetcher: typeof fetch,
  input: RequestInfo | URL,
  init: Omit<RequestInit, "body">,
  payload: Record<string, unknown>,
) {
  const signal = init.signal ?? AbortSignal.timeout(LLM_REQUEST_TIMEOUT_MS);
  try {
    return await fetcher(input, {
      ...init,
      signal,
      body: JSON.stringify(redactLlmPayload(payload)),
    });
  } catch (error) {
    const name = error instanceof Error ? error.name : "";
    if (signal.aborted && (name === "TimeoutError" || name === "AbortError")) {
      throw new LlmTimeoutError();
    }
    throw error;
  }
}

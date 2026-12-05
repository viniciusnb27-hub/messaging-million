import { describe, expect, it, vi } from "vitest";
import { captureAndLinkVoiceTranscriptionJob } from "../../supabase/functions/_shared/voice-transcription-capture.ts";

const uuid = {
  empresa: "00000000-0000-4000-8000-000000000001",
  device: "00000000-0000-4000-8000-000000000002",
  message: "00000000-0000-4000-8000-000000000003",
  conversation: "00000000-0000-4000-8000-000000000004",
  agent: "00000000-0000-4000-8000-000000000005",
  job: "00000000-0000-4000-8000-000000000006",
  authorization: "00000000-0000-4000-8000-000000000007",
};

const request = {
  provider: "evolution" as const,
  empresaId: uuid.empresa,
  deviceId: uuid.device,
  externalMessageId: "EVOLUTION-MESSAGE-1",
  mimeType: "audio/ogg; codecs=opus",
  byteLength: 128,
  incomingMessageId: uuid.message,
  conversationId: uuid.conversation,
  agentId: uuid.agent,
  contactNumber: "+5541992345678",
};

function serviceWith(
  implementation: (name: string, parameters: Record<string, unknown>) => unknown,
) {
  const rpc = vi.fn(async (name: string, parameters: Record<string, unknown>) =>
    implementation(name, parameters),
  );
  return { service: { rpc }, rpc };
}

describe("voice transcription capture and lifecycle link", () => {
  it("captures and links an opaque idempotent receipt without media or transcript persistence", async () => {
    const expectedMediaSha256 = "a".repeat(64);
    const { service, rpc } = serviceWith((name) => {
      if (name === "eva_voice_transcription_service_capture_job") {
        return { data: uuid.job, error: null };
      }
      if (name === "eva_voice_capture_resolve_conversation") {
        return {
          data: [
            {
              authorization_id: uuid.authorization,
              synthetic_audio_sha256: expectedMediaSha256,
            },
          ],
          error: null,
        };
      }
      if (name === "eva_voice_transcription_service_link_job") {
        return { data: true, error: null };
      }
      throw new Error(`Unexpected RPC: ${name}`);
    });

    const first = await captureAndLinkVoiceTranscriptionJob({ service, ...request });
    const second = await captureAndLinkVoiceTranscriptionJob({ service, ...request });

    expect(first).toEqual(second);
    expect(first).toEqual({
      status: "ready",
      jobId: uuid.job,
      idempotencyKeyHash: expect.stringMatching(/^[0-9a-f]{64}$/),
      expectedMediaSha256,
    });
    expect(rpc.mock.calls.map(([name]) => name)).toEqual([
      "eva_voice_transcription_service_capture_job",
      "eva_voice_capture_resolve_conversation",
      "eva_voice_transcription_service_link_job",
      "eva_voice_transcription_service_capture_job",
      "eva_voice_capture_resolve_conversation",
      "eva_voice_transcription_service_link_job",
    ]);
    expect(rpc.mock.calls[0][1].p_idempotency_key_hash).toBe(
      rpc.mock.calls[3][1].p_idempotency_key_hash,
    );
    expect(rpc.mock.calls[1][1]).toMatchObject({
      p_empresa_id: uuid.empresa,
      p_device_id: uuid.device,
      p_conversation_id: uuid.conversation,
    });

    const persistedArguments = JSON.stringify(rpc.mock.calls);
    expect(persistedArguments).not.toMatch(
      /evolution_message|audio_(bytes|base64|url)|media_(bytes|base64|url)|transcript_(text|content)|api_key/i,
    );
  });

  it("fails closed when no armed central EVA authorization is available", async () => {
    const { service, rpc } = serviceWith((name) => {
      if (name === "eva_voice_transcription_service_capture_job") {
        return { data: uuid.job, error: null };
      }
      if (name === "eva_voice_capture_resolve_conversation") {
        return { data: [], error: null };
      }
      throw new Error(`Unexpected RPC: ${name}`);
    });

    await expect(captureAndLinkVoiceTranscriptionJob({ service, ...request })).resolves.toEqual({
      status: "skipped",
      reason: "authorization_unavailable",
    });
    expect(rpc).toHaveBeenCalledTimes(2);
  });

  it("accepts a next-inbound authorization with null synthetic hash", async () => {
    const { service } = serviceWith((name) => {
      if (name === "eva_voice_transcription_service_capture_job")
        return { data: uuid.job, error: null };
      if (name === "eva_voice_capture_resolve_conversation") {
        return {
          data: [{ authorization_id: uuid.authorization, synthetic_audio_sha256: null }],
          error: null,
        };
      }
      if (name === "eva_voice_transcription_service_link_job") return { data: true, error: null };
      throw new Error(`Unexpected RPC: ${name}`);
    });
    await expect(
      captureAndLinkVoiceTranscriptionJob({ service, ...request }),
    ).resolves.toMatchObject({
      status: "ready",
      expectedMediaSha256: null,
    });
  });

  it("passes the EVA conversation identity even when the provider contact is an LID", async () => {
    const { service, rpc } = serviceWith((name) => {
      if (name === "eva_voice_transcription_service_capture_job")
        return { data: uuid.job, error: null };
      if (name === "eva_voice_capture_resolve_conversation") {
        return {
          data: [{ authorization_id: uuid.authorization, synthetic_audio_sha256: null }],
          error: null,
        };
      }
      if (name === "eva_voice_transcription_service_link_job") return { data: true, error: null };
      throw new Error(`Unexpected RPC: ${name}`);
    });

    await expect(
      captureAndLinkVoiceTranscriptionJob({
        service,
        ...request,
        contactNumber: "123456789012345@lid",
      }),
    ).resolves.toMatchObject({ status: "ready" });

    const [, parameters] = rpc.mock.calls.find(
      ([name]) => name === "eva_voice_capture_resolve_conversation",
    )!;
    expect(parameters).toMatchObject({ p_conversation_id: uuid.conversation });
  });

  it("records the opaque UAZAPI message reference before linking a retryable job", async () => {
    const { service, rpc } = serviceWith((name, parameters) => {
      if (name === "eva_voice_transcription_service_capture_job")
        return { data: uuid.job, error: null };
      if (name === "eva_voice_transcription_service_record_provider_reference") {
        expect(parameters).toMatchObject({
          p_job_id: uuid.job,
          p_provider: "uazapi",
          p_provider_message_reference: request.externalMessageId,
        });
        return { data: true, error: null };
      }
      if (name === "eva_voice_capture_resolve_conversation") {
        return {
          data: [{ authorization_id: uuid.authorization, synthetic_audio_sha256: null }],
          error: null,
        };
      }
      if (name === "eva_voice_transcription_service_link_job") return { data: true, error: null };
      throw new Error(`Unexpected RPC: ${name}`);
    });

    await expect(
      captureAndLinkVoiceTranscriptionJob({
        service,
        ...request,
        provider: "uazapi",
        providerMessageReference: request.externalMessageId,
      }),
    ).resolves.toMatchObject({ status: "ready", jobId: uuid.job });
    expect(rpc.mock.calls.map(([name]) => name)).toContain(
      "eva_voice_transcription_service_record_provider_reference",
    );
  });

  it("rejects invalid media metadata before any database call", async () => {
    const { service, rpc } = serviceWith(() => {
      throw new Error("RPC must not be called");
    });

    await expect(
      captureAndLinkVoiceTranscriptionJob({
        service,
        ...request,
        mimeType: "text/plain",
      }),
    ).resolves.toEqual({ status: "skipped", reason: "invalid_capture_scope" });
    expect(rpc).not.toHaveBeenCalled();
  });
});

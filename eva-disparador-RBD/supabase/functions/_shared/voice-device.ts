// Escolhe o chip do teste de voz e do render da biblioteca.
// Flag eva.voz_todos_chips DESLIGADA (ou sem empresa_id): comportamento antigo, canário no Chip06.
// Flag LIGADA: a EVA decide por empresa (chip pedido, chip da conversa de teste ou único conectado).
// Função pura sobre um cliente mínimo, para teste unitário sem rede.

export type VoiceDeviceResolution =
  | { ok: true; deviceId: string; empresaId: string; mode: "legacy_chip06" | "all_chips" }
  | { ok: false; reason: string };

type Row = Record<string, unknown>;
type Result<T> = PromiseLike<{ data: T | null; error: unknown }>;

export type VoiceDeviceClient = {
  rpc: (fn: string, args: Row) => Result<unknown>;
  from: (table: string) => {
    select: (columns: string) => {
      eq: (
        column: string,
        value: unknown,
      ) => {
        ilike: (column: string, value: string) => { maybeSingle: () => Result<Row> };
        is: (column: string, value: null) => { maybeSingle: () => Result<Row> };
      };
    };
  };
};

async function legacyChip06(
  service: VoiceDeviceClient,
  expectedEmpresaId?: string | null,
): Promise<VoiceDeviceResolution> {
  const { data: device, error } = await service
    .from("devices")
    .select("id")
    .eq("provider", "uazapi")
    .ilike("instance_name", "chip06")
    .maybeSingle();
  if (error || typeof device?.id !== "string") return { ok: false, reason: "chip06_unavailable" };
  const { data: assignment, error: assignmentError } = await service
    .from("device_empresa_assignments")
    .select("empresa_id")
    .eq("device_id", device.id)
    .is("released_at", null)
    .maybeSingle();
  if (assignmentError || typeof assignment?.empresa_id !== "string") {
    return { ok: false, reason: "chip06_without_operation" };
  }
  // Com empresa informada, o canário só vale se o Chip06 for dessa empresa.
  if (expectedEmpresaId && assignment.empresa_id !== expectedEmpresaId) {
    return { ok: false, reason: "chip06_other_empresa" };
  }
  return { ok: true, deviceId: device.id, empresaId: assignment.empresa_id, mode: "legacy_chip06" };
}

export async function resolveVoiceDevice(
  service: VoiceDeviceClient,
  input: { empresaId?: string | null; deviceId?: string | null; phoneHash?: string | null },
): Promise<VoiceDeviceResolution> {
  if (!input.empresaId) return legacyChip06(service, input.empresaId);
  const { data, error } = await service.rpc("eva_voice_test_device_resolve", {
    p_empresa_id: input.empresaId,
    p_phone_hash: input.phoneHash ?? null,
    p_device_id: input.deviceId ?? null,
  });
  if (error) return { ok: false, reason: "resolver_unavailable" };
  const result = (data ?? {}) as Row;
  if (result.ok === true && typeof result.device_id === "string") {
    return { ok: true, deviceId: result.device_id, empresaId: input.empresaId, mode: "all_chips" };
  }
  // Flag desligada para a empresa: segue o canário antigo, sem mudança de comportamento.
  if (result.reason === "flag_off") return legacyChip06(service, input.empresaId);
  return { ok: false, reason: typeof result.reason === "string" ? result.reason : "device_denied" };
}

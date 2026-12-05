// Chip em uso por agente: tem vínculo ativo ou em drenagem em public.agent_devices.
// O aquecimento recusa esse chip (eva_automind_enroll_begin), então a Edge confere antes
// de colocá-lo no grupo e avisa a tela, para ela não oferecer "Aquecer".
type RotationQuery = {
  from: (table: string) => {
    select: (columns: string) => {
      in: (
        column: string,
        values: string[],
      ) => {
        in: (
          column: string,
          values: string[],
        ) => PromiseLike<{ data: { device_id: string }[] | null; error: unknown }>;
      };
    };
  };
};

export const ROTATION_LIFECYCLES = ["active", "draining"];

/** Devolve o conjunto de chips (entre `deviceIds`) que têm agente ativo ou em drenagem. */
export async function chipsInSalesRotation(
  client: unknown,
  deviceIds: readonly string[],
): Promise<Set<string>> {
  if (deviceIds.length === 0) return new Set();
  const { data, error } = await (client as RotationQuery)
    .from("agent_devices")
    .select("device_id")
    .in("device_id", [...deviceIds])
    .in("lifecycle", ROTATION_LIFECYCLES);
  if (error) throw error;
  return new Set((data ?? []).map((row) => row.device_id));
}

export const CHIP_IN_AGENT_MESSAGE = "Em uso por agente: tire o chip do agente antes de aquecer.";

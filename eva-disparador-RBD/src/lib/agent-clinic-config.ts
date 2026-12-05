type QueryError = { message: string } | null;

type ClinicConfigTable = {
  update(values: Record<string, unknown>): {
    eq(
      column: "agent_id",
      value: string,
    ): {
      select(columns: "id"): PromiseLike<{ data: unknown[] | null; error: QueryError }>;
    };
  };
  insert(values: Record<string, unknown>): PromiseLike<{ error: QueryError }>;
};

export type ClinicConfigClient = {
  from(table: "agent_clinic_config"): ClinicConfigTable;
};

/**
 * Saves an agent's clinic config without an upsert. PostgREST's upsert writes
 * `ON CONFLICT (agent_id) DO UPDATE SET agent_id = EXCLUDED.agent_id, ...`, and in
 * production `authenticated` has no UPDATE on agent_clinic_config.agent_id (column
 * grants), so every save failed with "permission denied for table agent_clinic_config"
 * and the wizard never reached the chip pool step. Update first; insert only if no row.
 */
export async function saveAgentClinicConfig(
  client: ClinicConfigClient,
  agentId: string,
  fields: Record<string, unknown>,
): Promise<{ error: QueryError }> {
  const { agent_id: _ignored, ...updatable } = fields;
  const { data, error } = await client
    .from("agent_clinic_config")
    .update(updatable)
    .eq("agent_id", agentId)
    .select("id");
  if (error) return { error };
  if (data && data.length > 0) return { error: null };
  return client.from("agent_clinic_config").insert({ ...updatable, agent_id: agentId });
}

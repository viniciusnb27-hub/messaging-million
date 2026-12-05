import { supabase } from "../../../lib/supabase";
import {
  genericEntityKinds,
  type ColumnMapping,
  type GenericEntityKind,
  type MappingPreset,
} from "./types";

/** Presets por tenant ficam em `import_mapping_profiles` (+ `import_column_mappings`). */

interface ProfileRow {
  id: string;
  code: string;
  name: string;
  target_entity_type: string;
  delimiter: string | null;
  header_row: number;
  configuration: unknown;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function stringMap(value: unknown): Record<string, string> {
  if (!isRecord(value)) return {};
  return Object.fromEntries(
    Object.entries(value).filter(
      (entry): entry is [string, string] => typeof entry[1] === "string",
    ),
  );
}

export function presetFromRow(row: ProfileRow): MappingPreset | undefined {
  const entity = row.target_entity_type as GenericEntityKind;
  if (!genericEntityKinds.includes(entity)) return undefined;
  const configuration = isRecord(row.configuration) ? row.configuration : {};
  const delimiter = row.delimiter;
  return {
    code: row.code,
    name: row.name,
    entity,
    mapping: stringMap(configuration.mapping),
    defaults: stringMap(configuration.defaults),
    ...(delimiter === ";" || delimiter === "," || delimiter === "\t" ? { delimiter } : {}),
    headerRow: row.header_row,
  };
}

export async function listPresets(
  organizationId: string,
  entity?: GenericEntityKind,
): Promise<MappingPreset[]> {
  let query = supabase
    .from("import_mapping_profiles")
    .select("id, code, name, target_entity_type, delimiter, header_row, configuration")
    .eq("organization_id", organizationId)
    .eq("status", "ACTIVE")
    .order("name");
  if (entity) query = query.eq("target_entity_type", entity);
  const { data, error } = await query;
  if (error) throw new Error(error.message);
  return ((data ?? []) as ProfileRow[]).flatMap((row) => presetFromRow(row) ?? []);
}

/** Salva (ou atualiza) o mapeamento do tenant. O código identifica o preset. */
export async function savePreset(organizationId: string, preset: MappingPreset): Promise<void> {
  const { data, error } = await supabase
    .from("import_mapping_profiles")
    .upsert(
      {
        organization_id: organizationId,
        code: preset.code,
        name: preset.name,
        target_entity_type: preset.entity,
        source_format: "CSV",
        delimiter: preset.delimiter ?? null,
        header_row: preset.headerRow ?? 1,
        status: "ACTIVE",
        configuration: { mapping: preset.mapping, defaults: preset.defaults ?? {} },
      },
      { onConflict: "organization_id,code" },
    )
    .select("id")
    .single();
  if (error || !data) throw new Error(error?.message ?? "Não foi possível salvar o mapeamento.");

  const profileId = String(data.id);
  const removed = await supabase
    .from("import_column_mappings")
    .delete()
    .eq("mapping_profile_id", profileId);
  if (removed.error) throw new Error(removed.error.message);
  const rows = columnRows(profileId, preset.mapping);
  if (rows.length === 0) return;
  const inserted = await supabase.from("import_column_mappings").insert(rows);
  if (inserted.error) throw new Error(inserted.error.message);
}

export function columnRows(profileId: string, mapping: ColumnMapping) {
  return Object.entries(mapping).map(([targetPath, sourceColumn], index) => ({
    mapping_profile_id: profileId,
    source_column: sourceColumn,
    target_path: targetPath,
    sort_order: index,
  }));
}

export type FranchiseWorkspaceBrandingInput = {
  unitId: string;
  unitName: string;
  unitCode?: string | null;
};

/**
 * Presentation-only model for a franchise workspace inside the single EVA.
 *
 * This model intentionally carries no tenant, membership, role, capability,
 * provider or credential decision. Those remain authoritative in the EVA
 * runtime context and server-side/RLS policies.
 */
export function buildFranchiseWorkspaceBranding({
  unitId,
  unitName,
  unitCode,
}: FranchiseWorkspaceBrandingInput) {
  const normalizedName = unitName.trim() || "Unidade EVA";
  const normalizedCode = unitCode?.trim() || null;

  return {
    workspaceLabel: "Espaço da franquia",
    eyebrow: "EVA • Franquia",
    title: normalizedName,
    subtitle: normalizedCode ? `Unidade ${normalizedCode}` : `Unidade ${unitId.slice(0, 8)}`,
    description:
      "Visão operacional da sua unidade dentro da plataforma EVA. A apresentação não cria uma instância, credencial ou autoridade independente.",
  } as const;
}

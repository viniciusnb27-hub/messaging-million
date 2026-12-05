/**
 * Padrões sugeridos de juros, multa e mora para os perfis escolhidos por
 * `VITE_TENANT_PROFILE` (flow, celomar).
 *
 * O perfil padrão (cruzeiro) usa o tenant.generated.json, que o provision já
 * grava com `metadata.chargeTermsDefaults`. Os perfis flow e celomar leem o JSON
 * cru de tenants/<slug>.json, sem esse campo: aqui copiamos
 * `chargeTerms.suggestedDefaults` de config/tenants/<slug>/business-rules.json no
 * mesmo formato do provision (tools/provision/src/business-rules.ts). A leitura e
 * a validação de cada campo continuam em components/financing/tenant-charge-terms.
 */

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function withProfileChargeTerms(tenant: unknown, rules: unknown, source: string): unknown {
  if (!isRecord(tenant)) return tenant;
  const metadata = isRecord(tenant.metadata) ? tenant.metadata : {};
  if (metadata.chargeTermsDefaults !== undefined) return tenant;
  if (!isRecord(rules) || !isRecord(rules.chargeTerms)) return tenant;
  const suggested = rules.chargeTerms.suggestedDefaults;
  if (!isRecord(suggested) || Object.keys(suggested).length === 0) return tenant;
  const status = rules.chargeTerms.suggestedDefaultsStatus;
  return {
    ...tenant,
    metadata: {
      ...metadata,
      chargeTermsDefaults: {
        status: typeof status === "string" ? status : "SUGGESTION",
        source,
        defaults: suggested,
      },
    },
  };
}

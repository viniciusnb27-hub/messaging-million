export function normalizeCep(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (!/^\d{8}$/.test(digits)) throw new Error("invalid_cep");
  return digits;
}

export function normalizeDdd(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (!/^\d{2}$/.test(digits)) throw new Error("invalid_ddd");
  return digits;
}

export function geoContext(input: { ddd?: string; cep?: string }) {
  return {
    ddd: input.ddd ? normalizeDdd(input.ddd) : null,
    cep: input.cep ? normalizeCep(input.cep) : null,
    coordinates_precision: "external_unverified",
    timezone_authority: "not_guaranteed",
  };
}

// Helpers used by the Simulator to mirror the process-message clinic logic
// on the client side (capture, validate, checklist, reprompt).

export type CapturedField = "name" | "cpf" | "email" | "birth_date" | string;
export type LeadData = Record<string, string>;

export type CaptureResult =
  | { ok: true; field: string; raw: string; normalized: string }
  | { ok: false; field: string; raw: string; error: string };

export function parseLeadFields(text: string): CaptureResult[] {
  const results: CaptureResult[] = [];
  const re = /SET_LEAD_FIELD\s*:\s*([a-zA-Z_][\w]*)\s*=\s*([^\n\r]+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(text)) !== null) {
    const field = m[1].trim();
    const raw = m[2].trim();
    results.push(validateField(field, raw));
  }
  return results;
}

export function validateField(field: string, raw: string): CaptureResult {
  const value = raw.trim();
  if (!value) return { ok: false, field, raw, error: "vazio" };
  if (field === "cpf") {
    const digits = value.replace(/\D/g, "");
    if (digits.length !== 11) return { ok: false, field, raw, error: "CPF deve ter 11 dígitos" };
    return { ok: true, field, raw, normalized: digits };
  }
  if (field === "name") {
    if (value.split(/\s+/).filter(Boolean).length < 2)
      return { ok: false, field, raw, error: "nome incompleto (precisa sobrenome)" };
    return { ok: true, field, raw, normalized: value };
  }
  if (field === "email") {
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value))
      return { ok: false, field, raw, error: "e-mail inválido" };
    return { ok: true, field, raw, normalized: value.toLowerCase() };
  }
  if (field === "birth_date") {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value))
      return { ok: false, field, raw, error: "formato deve ser YYYY-MM-DD" };
    return { ok: true, field, raw, normalized: value };
  }
  return { ok: true, field, raw, normalized: value };
}

export function stripClinicTokens(text: string): string {
  return text
    .replace(/SET_LEAD_FIELD\s*:\s*[a-zA-Z_][\w]*\s*=\s*[^\n\r]+/g, "")
    .replace(/CREATE_CLINIC_ACCOUNT/g, "")
    .replace(/SEND_REGISTRATION_LINK/g, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

export function checkChecklist(
  leadData: LeadData,
  requiredFields: string[],
): { missing: string[]; invalid: string[]; ok: string[] } {
  const missing: string[] = [];
  const invalid: string[] = [];
  const ok: string[] = [];
  for (const f of requiredFields) {
    const v = (leadData[f] ?? "").toString().trim();
    if (!v) {
      missing.push(f);
      continue;
    }
    const check = validateField(f, v);
    if (!check.ok) invalid.push(f);
    else ok.push(f);
  }
  return { missing, invalid, ok };
}

export function buildRepromptForMissing(missing: string[], invalid: string[]): string {
  const parts = [
    missing.length ? `faltando: ${missing.join(", ")}` : "",
    invalid.length ? `inválido: ${invalid.join(", ")}` : "",
  ]
    .filter(Boolean)
    .join(" | ");
  return `[SYSTEM: Não foi possível criar a conta na clínica — ${parts}. Peça ao lead o(s) dado(s) faltante(s)/corretos, UM POR VEZ, sem mencionar erro técnico. NÃO emita CREATE_CLINIC_ACCOUNT novamente até coletar tudo.]`;
}

export function buildCreatePayload(
  leadData: LeadData,
  requiredFields: string[],
  phone: string,
): Record<string, string> {
  const body: Record<string, string> = { phone };
  for (const f of requiredFields) {
    const v = (leadData[f] ?? "").toString().trim();
    if (!v) continue;
    const c = validateField(f, v);
    body[f] = c.ok ? c.normalized : v;
  }
  return body;
}

export function maskToken(t?: string | null): string {
  if (!t) return "";
  if (t.length <= 8) return "***";
  return `${t.slice(0, 4)}…${t.slice(-4)}`;
}

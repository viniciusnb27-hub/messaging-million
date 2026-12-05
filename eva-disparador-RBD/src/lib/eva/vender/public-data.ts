import { isNumericCnpj, isValidCep, isValidCnpj, onlyCnpjChars, onlyDigits } from "./masks";

/**
 * Consulta de CNPJ e CEP para preencher o formulário do vendedor.
 *
 * A integração oficial (`eva-public-data`) exige a capacidade `integrations.read`, que o
 * vendedor não tem; por isso a tela consulta direto a BrasilAPI e o ViaCEP. Só o número
 * consultado sai do navegador (nenhum nome, telefone ou e-mail). Qualquer falha (rede, tempo,
 * CSP, não encontrado) devolve `null` e o vendedor digita à mão, sem aviso de erro.
 * O dígito verificador é conferido ANTES de sair a consulta.
 */
export type CnpjInfo = {
  legalName: string;
  city: string;
  state: string;
  postalCode: string;
};
export type CepInfo = { city: string; state: string; street: string };

export const PUBLIC_DATA_TIMEOUT_MS = 6000;
type FetchLike = (input: string, init?: { signal?: AbortSignal }) => Promise<Response>;

async function getJson(url: string, fetchImpl: FetchLike): Promise<Record<string, unknown> | null> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), PUBLIC_DATA_TIMEOUT_MS);
  try {
    const response = await fetchImpl(url, { signal: controller.signal });
    if (!response.ok) return null;
    const body: unknown = await response.json();
    return body && typeof body === "object" && !Array.isArray(body)
      ? (body as Record<string, unknown>)
      : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

const text = (value: unknown) => (typeof value === "string" ? value.trim() : "");

export async function lookupCnpj(
  value: string,
  fetchImpl: FetchLike = (input, init) => fetch(input, init),
): Promise<CnpjInfo | null> {
  // As bases públicas ainda não consultam CNPJ alfanumérico: o vendedor digita a razão social.
  if (!isNumericCnpj(value) || !isValidCnpj(value)) return null;
  const body = await getJson(
    `https://brasilapi.com.br/api/cnpj/v1/${onlyCnpjChars(value)}`,
    fetchImpl,
  );
  if (!body) return null;
  const legalName = text(body.razao_social);
  if (!legalName) return null;
  return {
    legalName,
    city: text(body.municipio),
    state: text(body.uf).toUpperCase(),
    postalCode: onlyDigits(text(body.cep)),
  };
}

export async function lookupCep(
  value: string,
  fetchImpl: FetchLike = (input, init) => fetch(input, init),
): Promise<CepInfo | null> {
  if (!isValidCep(value)) return null;
  const cep = onlyDigits(value);
  const primary = await getJson(`https://brasilapi.com.br/api/cep/v1/${cep}`, fetchImpl);
  if (primary && text(primary.city)) {
    return {
      city: text(primary.city),
      state: text(primary.state).toUpperCase(),
      street: text(primary.street),
    };
  }
  const fallback = await getJson(`https://viacep.com.br/ws/${cep}/json/`, fetchImpl);
  if (fallback && !fallback.erro && text(fallback.localidade)) {
    return {
      city: text(fallback.localidade),
      state: text(fallback.uf).toUpperCase(),
      street: text(fallback.logradouro),
    };
  }
  return null;
}

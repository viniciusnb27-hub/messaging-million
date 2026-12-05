// Validador mínimo dos schemas Open Delivery v1.7.1 (seção Logistics), lidos do fixture extraído de
// openapi.yaml. Cobre o que a spec usa: $ref, allOf, oneOf/anyOf, type, required, enum, items,
// min/maxLength, min/maxItems e formatos uuid, date-time e URI. Campos extras são aceitos (como na spec).
import fixture from "../../fixtures/open-delivery-1.7.1-logistics.json";
import orders from "../../fixtures/open-delivery-1.7.1-orders.json";

type Schema = Record<string, any>;
// Orders (Ordering Application) soma-se a Logistics; nomes comuns vêm da mesma spec.
const schemas = { ...fixture.schemas, ...orders.schemas } as Record<string, Schema>;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;

function check(node: Schema, value: unknown, path: string, out: string[]): void {
  if (node.$ref) {
    const name = String(node.$ref).replace("#/components/schemas/", "");
    const target = schemas[name];
    if (!target) return void out.push(`${path}: $ref desconhecido ${name}`);
    return check(target, value, path, out);
  }
  for (const sub of node.allOf ?? []) check(sub, value, path, out);
  for (const key of ["oneOf", "anyOf"] as const) {
    if (!node[key]) continue;
    const ok = (node[key] as Schema[]).some((sub) => {
      const tmp: string[] = [];
      check(sub, value, path, tmp);
      return tmp.length === 0;
    });
    if (!ok) out.push(`${path}: nenhum ${key} confere`);
  }
  if (value === null || value === undefined) {
    if (node.nullable !== true) out.push(`${path}: nulo`);
    return;
  }
  const t = node.type as string | undefined;
  if (t === "string") {
    if (typeof value !== "string") return void out.push(`${path}: esperava string`);
    if (node.minLength !== undefined && value.length < node.minLength)
      out.push(`${path}: menor que minLength ${node.minLength}`);
    if (node.maxLength !== undefined && value.length > node.maxLength)
      out.push(`${path}: maior que maxLength ${node.maxLength}`);
    const fmt = String(node.format ?? "").toLowerCase();
    if (fmt === "uuid" && !UUID.test(value)) out.push(`${path}: não é uuid`);
    if (fmt === "date-time" && (!DATE_TIME.test(value) || Number.isNaN(Date.parse(value))))
      out.push(`${path}: não é date-time`);
    if (fmt === "uri") {
      try {
        new URL(value);
      } catch {
        out.push(`${path}: não é URI`);
      }
    }
  } else if (t === "integer") {
    if (!Number.isInteger(value)) return void out.push(`${path}: esperava inteiro`);
  } else if (t === "number") {
    if (typeof value !== "number" || !Number.isFinite(value))
      return void out.push(`${path}: esperava número`);
  } else if (t === "boolean") {
    if (typeof value !== "boolean") return void out.push(`${path}: esperava booleano`);
  } else if (t === "array") {
    if (!Array.isArray(value)) return void out.push(`${path}: esperava array`);
    if (node.minItems !== undefined && value.length < node.minItems)
      out.push(`${path}: poucos itens`);
    if (node.maxItems !== undefined && value.length > node.maxItems)
      out.push(`${path}: itens demais`);
    if (node.items) value.forEach((v, i) => check(node.items, v, `${path}[${i}]`, out));
  } else if (t === "object" || node.properties || node.required) {
    if (typeof value !== "object" || Array.isArray(value))
      return void out.push(`${path}: esperava objeto`);
    const obj = value as Record<string, unknown>;
    for (const r of node.required ?? [])
      if (obj[r] === undefined) out.push(`${path}.${r}: obrigatório ausente`);
    for (const [k, sub] of Object.entries<Schema>(node.properties ?? {}))
      if (obj[k] !== undefined) check(sub, obj[k], `${path}.${k}`, out);
  }
  if (node.enum && !node.enum.includes(value)) out.push(`${path}: fora do enum (${String(value)})`);
}

// Devolve a lista de violações (vazia = conforme).
export function validateOd(schema: string, value: unknown): string[] {
  const out: string[] = [];
  if (!schemas[schema]) return [`schema desconhecido ${schema}`];
  check({ $ref: `#/components/schemas/${schema}` }, value, "$", out);
  return out;
}

// Regra textual da spec: com event.type fora de PENDING/REJECTED/CANCELLED, vehicle, deliveryPrice,
// eta e deliveryPerson são obrigatórios. O schema OpenAPI não expressa isso; conferimos à mão.
export function validateDeliveryEvent(body: Record<string, any>): string[] {
  const out = validateOd("DeliveryOrderEvent", body);
  if (!["PENDING", "REJECTED", "CANCELLED"].includes(body.event?.type)) {
    for (const f of ["vehicle", "deliveryPrice", "eta", "deliveryPerson"])
      if (body[f] === undefined) out.push(`$.${f}: obrigatório fora de PENDING/REJECTED/CANCELLED`);
  }
  return out;
}

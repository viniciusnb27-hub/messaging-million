/**
 * Validador mínimo de JSON Schema (subconjunto do draft 2020-12) para os
 * testes de config/business-rules-v2.schema.json, sem dependência nova.
 * Palavra-chave fora da lista faz o teste falhar, para nunca ignorar uma regra
 * do esquema em silêncio.
 */

export interface SchemaError {
  path: string;
  message: string;
}

const SUPPORTED_KEYWORDS = new Set([
  "$schema",
  "$id",
  "$defs",
  "$ref",
  "title",
  "description",
  "type",
  "const",
  "enum",
  "anyOf",
  "properties",
  "required",
  "additionalProperties",
  "propertyNames",
  "items",
  "minItems",
  "uniqueItems",
  "minimum",
  "maximum",
  "minLength",
  "pattern",
]);

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function deepEqual(left: unknown, right: unknown): boolean {
  if (left === right) return true;
  if (Array.isArray(left) && Array.isArray(right)) {
    return (
      left.length === right.length && left.every((item, index) => deepEqual(item, right[index]))
    );
  }
  if (isRecord(left) && isRecord(right)) {
    const keys = Object.keys(left);
    return (
      keys.length === Object.keys(right).length &&
      keys.every((key) => key in right && deepEqual(left[key], right[key]))
    );
  }
  return false;
}

function matchesType(value: unknown, type: string): boolean {
  switch (type) {
    case "integer":
      return typeof value === "number" && Number.isInteger(value);
    case "number":
      return typeof value === "number" && Number.isFinite(value);
    case "object":
      return isRecord(value);
    case "array":
      return Array.isArray(value);
    case "null":
      return value === null;
    case "string":
    case "boolean":
      return typeof value === type;
    default:
      throw new Error(`Tipo de JSON Schema não suportado: ${type}`);
  }
}

function resolveRef(root: unknown, ref: string): unknown {
  if (!ref.startsWith("#/")) throw new Error(`Só $ref local é suportado: ${ref}`);
  const target = ref
    .slice(2)
    .split("/")
    .reduce<unknown>((node, key) => (isRecord(node) ? node[key] : undefined), root);
  if (target === undefined) throw new Error(`$ref sem destino: ${ref}`);
  return target;
}

export function validateJsonSchema(
  root: unknown,
  value: unknown,
  schema: unknown = root,
  path = "$",
): SchemaError[] {
  if (schema === true) return [];
  if (schema === false) return [{ path, message: "valor não permitido" }];
  if (!isRecord(schema)) throw new Error(`Esquema inválido em ${path}`);
  for (const keyword of Object.keys(schema)) {
    if (!SUPPORTED_KEYWORDS.has(keyword)) {
      throw new Error(`Palavra-chave de JSON Schema não suportada no teste: ${keyword}`);
    }
  }

  const errors: SchemaError[] = [];
  if (typeof schema.$ref === "string") {
    errors.push(...validateJsonSchema(root, value, resolveRef(root, schema.$ref), path));
  }

  if (schema.type !== undefined) {
    const types = (Array.isArray(schema.type) ? schema.type : [schema.type]).map(String);
    if (!types.some((type) => matchesType(value, type))) {
      return [...errors, { path, message: `tipo esperado: ${types.join(" | ")}` }];
    }
  }
  if ("const" in schema && !deepEqual(value, schema.const)) {
    errors.push({ path, message: `valor esperado: ${JSON.stringify(schema.const)}` });
  }
  if (Array.isArray(schema.enum)) {
    const options = schema.enum as unknown[];
    if (!options.some((option) => deepEqual(option, value))) {
      errors.push({ path, message: `valor fora da lista: ${JSON.stringify(value)}` });
    }
  }
  if (Array.isArray(schema.anyOf)) {
    const branches = (schema.anyOf as unknown[]).map((branch) =>
      validateJsonSchema(root, value, branch, path),
    );
    if (!branches.some((branchErrors) => branchErrors.length === 0)) {
      errors.push({
        path,
        message: `nenhuma alternativa aceita ${JSON.stringify(value)}`,
      });
    }
  }

  if (typeof value === "number") {
    if (typeof schema.minimum === "number" && value < schema.minimum) {
      errors.push({ path, message: `mínimo ${schema.minimum}` });
    }
    if (typeof schema.maximum === "number" && value > schema.maximum) {
      errors.push({ path, message: `máximo ${schema.maximum}` });
    }
  }
  if (typeof value === "string") {
    if (typeof schema.minLength === "number" && value.length < schema.minLength) {
      errors.push({ path, message: `texto com menos de ${schema.minLength} caracteres` });
    }
    if (typeof schema.pattern === "string" && !new RegExp(schema.pattern, "u").test(value)) {
      errors.push({ path, message: `texto fora do padrão ${schema.pattern}` });
    }
  }
  if (Array.isArray(value)) {
    if (typeof schema.minItems === "number" && value.length < schema.minItems) {
      errors.push({ path, message: `lista com menos de ${schema.minItems} itens` });
    }
    if (schema.uniqueItems === true) {
      const repeated = value.some((item, index) =>
        value.slice(index + 1).some((other) => deepEqual(item, other)),
      );
      if (repeated) errors.push({ path, message: "lista com itens repetidos" });
    }
    if (schema.items !== undefined) {
      value.forEach((item, index) => {
        errors.push(...validateJsonSchema(root, item, schema.items, `${path}[${index}]`));
      });
    }
  }
  if (isRecord(value)) {
    if (Array.isArray(schema.required)) {
      for (const key of schema.required as unknown[]) {
        if (typeof key === "string" && !(key in value)) {
          errors.push({ path, message: `campo obrigatório ausente: ${key}` });
        }
      }
    }
    const properties = isRecord(schema.properties) ? schema.properties : {};
    for (const [key, child] of Object.entries(value)) {
      const childPath = `${path}.${key}`;
      if (schema.propertyNames !== undefined) {
        errors.push(...validateJsonSchema(root, key, schema.propertyNames, `${childPath} (nome)`));
      }
      if (key in properties) {
        errors.push(...validateJsonSchema(root, child, properties[key], childPath));
      } else if (schema.additionalProperties !== undefined) {
        errors.push(...validateJsonSchema(root, child, schema.additionalProperties, childPath));
      }
    }
  }
  return errors;
}

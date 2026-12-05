const token = /{{\s*([a-zA-Z0-9_.-]+)\s*}}/g;

function readPath(values: Record<string, unknown>, path: string): unknown {
  return path.split(".").reduce<unknown>((current, key) => {
    if (current && typeof current === "object" && key in current)
      return (current as Record<string, unknown>)[key];
    return undefined;
  }, values);
}

function renderTemplateValue(value: unknown, path: string, strict: boolean): string {
  if (
    typeof value === "string" ||
    typeof value === "number" ||
    typeof value === "boolean" ||
    typeof value === "bigint"
  ) {
    return String(value);
  }
  if (value instanceof Date) return value.toISOString();
  if (strict) throw new Error(`Template value must be scalar: ${path}.`);
  return "";
}

export function renderNotificationTemplate(
  template: string,
  values: Record<string, unknown>,
  options: { strict?: boolean } = { strict: true },
): string {
  return template.replace(token, (_match, path: string) => {
    const value = readPath(values, path);
    if (value === undefined || value === null) {
      if (options.strict !== false) throw new Error(`Missing template value: ${path}.`);
      return "";
    }
    return renderTemplateValue(value, path, options.strict !== false);
  });
}

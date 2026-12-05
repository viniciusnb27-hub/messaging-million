import type { CustomFieldDefinition, FormDefinition, FormFieldDefinition } from "./types.js";

export interface FormValidationIssue {
  fieldCode: string;
  code: string;
  message: string;
}

function isEmpty(value: unknown): boolean {
  return (
    value === undefined ||
    value === null ||
    value === "" ||
    (Array.isArray(value) && value.length === 0)
  );
}

export function validateDynamicForm(input: {
  form: FormDefinition;
  fields: readonly CustomFieldDefinition[];
  values: Record<string, unknown>;
}): FormValidationIssue[] {
  const fieldByCode = new Map(input.fields.map((field) => [field.code, field]));
  const issues: FormValidationIssue[] = [];
  for (const section of input.form.sections) {
    for (const formField of section.fields) {
      const definition = fieldByCode.get(formField.fieldCode);
      if (!definition) {
        issues.push({
          fieldCode: formField.fieldCode,
          code: "UNKNOWN_FIELD",
          message: "Campo não existe no catálogo.",
        });
        continue;
      }
      const visible =
        !formField.visibleWhen || evaluateCondition(input.values, formField.visibleWhen);
      if (!visible) continue;
      const value = input.values[definition.code];
      const required = formField.requiredOverride ?? definition.required;
      if (required && isEmpty(value)) {
        issues.push({
          fieldCode: definition.code,
          code: "REQUIRED",
          message: `${formField.labelOverride ?? definition.label} é obrigatório.`,
        });
        continue;
      }
      if (isEmpty(value)) continue;
      const validation = definition.validation;
      if (typeof value === "string") {
        if (validation?.minLength !== undefined && value.length < validation.minLength) {
          issues.push({
            fieldCode: definition.code,
            code: "MIN_LENGTH",
            message: `Mínimo de ${validation.minLength} caracteres.`,
          });
        }
        if (validation?.maxLength !== undefined && value.length > validation.maxLength) {
          issues.push({
            fieldCode: definition.code,
            code: "MAX_LENGTH",
            message: `Máximo de ${validation.maxLength} caracteres.`,
          });
        }
        if (validation?.pattern && !new RegExp(validation.pattern).test(value)) {
          issues.push({
            fieldCode: definition.code,
            code: "PATTERN",
            message: "Formato inválido.",
          });
        }
      }
      if (typeof value === "number") {
        if (validation?.min !== undefined && value < validation.min)
          issues.push({
            fieldCode: definition.code,
            code: "MIN",
            message: `Valor mínimo: ${validation.min}.`,
          });
        if (validation?.max !== undefined && value > validation.max)
          issues.push({
            fieldCode: definition.code,
            code: "MAX",
            message: `Valor máximo: ${validation.max}.`,
          });
      }
      if (definition.options && ["SINGLE_SELECT", "MULTI_SELECT"].includes(definition.fieldType)) {
        const allowed = new Set(
          definition.options.filter((item) => item.active).map((item) => item.value),
        );
        const values = Array.isArray(value) ? value : [value];
        if (values.some((item) => !allowed.has(String(item)))) {
          issues.push({ fieldCode: definition.code, code: "OPTION", message: "Opção inválida." });
        }
      }
    }
  }
  return issues;
}

function evaluateCondition(
  values: Record<string, unknown>,
  condition: NonNullable<FormFieldDefinition["visibleWhen"]>,
): boolean {
  const actual = values[condition.fieldCode];
  if (condition.operator === "EQUALS") return actual === condition.value;
  if (condition.operator === "NOT_EQUALS") return actual !== condition.value;
  if (condition.operator === "IN")
    return Array.isArray(condition.value) && condition.value.includes(actual);
  return false;
}

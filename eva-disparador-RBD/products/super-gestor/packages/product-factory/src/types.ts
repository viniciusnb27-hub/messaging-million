export const FIELD_TYPES = [
  "TEXT",
  "LONG_TEXT",
  "INTEGER",
  "DECIMAL",
  "MONEY",
  "DATE",
  "DATETIME",
  "BOOLEAN",
  "SINGLE_SELECT",
  "MULTI_SELECT",
  "EMAIL",
  "PHONE",
  "CPF",
  "CNPJ",
  "FILE",
  "CUSTOMER_REFERENCE",
  "ASSET_REFERENCE",
] as const;
export type FieldType = (typeof FIELD_TYPES)[number];

export interface CustomFieldDefinition {
  code: string;
  label: string;
  entityType: string;
  fieldType: FieldType;
  required: boolean;
  searchable: boolean;
  sensitive: boolean;
  options?: Array<{ value: string; label: string; active: boolean }>;
  validation?: {
    minLength?: number;
    maxLength?: number;
    min?: number;
    max?: number;
    pattern?: string;
  };
  defaultValue?: unknown;
}

export interface FormFieldDefinition {
  fieldCode: string;
  labelOverride?: string;
  requiredOverride?: boolean;
  visibleWhen?: { fieldCode: string; operator: "EQUALS" | "NOT_EQUALS" | "IN"; value: unknown };
  width: 1 | 2 | 3 | 4 | 6 | 12;
  sortOrder: number;
}

export interface FormSectionDefinition {
  code: string;
  title: string;
  description?: string;
  sortOrder: number;
  fields: FormFieldDefinition[];
}

export interface FormDefinition {
  code: string;
  entityType: string;
  version: number;
  name: string;
  status: "DRAFT" | "ACTIVE" | "RETIRED";
  sections: FormSectionDefinition[];
}

export interface WorkflowRequirement {
  code: string;
  fieldPath: string;
  operator: "EXISTS" | "EQUALS" | "NOT_EQUALS" | "IN" | "GREATER_THAN" | "LESS_THAN";
  expected?: unknown;
  message: string;
}

export interface WorkflowActionDefinition {
  code: string;
  actionType:
    | "EMIT_EVENT"
    | "QUEUE_NOTIFICATION"
    | "CREATE_RECEIVABLES"
    | "ACTIVATE_AGREEMENT"
    | "SUSPEND_AGREEMENT"
    | "PROVISION_BENEFIT"
    | "CALCULATE_COMMISSION"
    | "CREATE_TASK"
    | "CALL_INTEGRATION";
  configuration: Record<string, unknown>;
  sortOrder: number;
}

export interface WorkflowTransitionDefinition {
  code: string;
  name: string;
  fromState: string;
  toState: string;
  allowedRoles: string[];
  requirements: WorkflowRequirement[];
  actions: WorkflowActionDefinition[];
}

export interface WorkflowDefinition {
  code: string;
  version: number;
  entityType: string;
  initialState: string;
  states: Array<{ code: string; name: string; terminal: boolean }>;
  transitions: WorkflowTransitionDefinition[];
}

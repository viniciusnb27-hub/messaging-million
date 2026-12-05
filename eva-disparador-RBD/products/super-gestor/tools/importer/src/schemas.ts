import { z } from "zod";
import { brDateToIso, brMoneyToCents } from "./br-format.js";

const emptyToUndefined = (value: unknown) =>
  typeof value === "string" && value.trim() === "" ? undefined : value;

const integerString = z.string().regex(/^-?\d+$/);
const nonNegativeIntegerString = z.string().regex(/^\d+$/);
const booleanString = z
  .enum(["true", "false", "1", "0", "TRUE", "FALSE"])
  .transform((value) => value.toLowerCase() === "true" || value === "1");
// Dates accept ISO (2026-12-31) or Brazilian (31/12/2026); money accepts cents (123456)
// or reais with comma (1.234,56). See br-format.ts.
const isoDate = z.preprocess(brDateToIso, z.iso.date());
const centsString = z.preprocess(brMoneyToCents, nonNegativeIntegerString);
const signedCentsString = z.preprocess(brMoneyToCents, integerString);
const optionalDate = z.preprocess(emptyToUndefined, isoDate.optional());
const optionalMoney = z.preprocess(emptyToUndefined, centsString.optional());
const optionalInteger = z.preprocess(emptyToUndefined, integerString.optional());
const optionalText = z.preprocess(emptyToUndefined, z.string().optional());

export const customerRowSchema = z.object({
  external_id: z.string().min(1),
  full_name: z.string().min(3),
  cpf: z.preprocess(
    emptyToUndefined,
    z
      .string()
      .regex(/^\d{11}$/)
      .optional(),
  ),
  birth_date: optionalDate,
  email: z.preprocess(emptyToUndefined, z.email().optional()),
  phone: z.preprocess(
    emptyToUndefined,
    z
      .string()
      .regex(/^\d{10,13}$/)
      .optional(),
  ),
  street: optionalText,
  number: optionalText,
  neighborhood: optionalText,
  city: optionalText,
  state: z.preprocess(emptyToUndefined, z.string().length(2).optional()),
  postal_code: optionalText,
  seller_code: optionalText,
  legacy_contract_number: optionalText,
  next_due_date: optionalDate,
  balance_cents: optionalMoney,
});

export const dependentRowSchema = z.object({
  customer_external_id: z.string().min(1),
  external_id: z.string().min(1),
  full_name: z.string().min(3),
  cpf: z.preprocess(
    emptyToUndefined,
    z
      .string()
      .regex(/^\d{11}$/)
      .optional(),
  ),
  birth_date: optionalDate,
  relationship: z.string().min(2),
  funeral_covered: booleanString,
  telemedicine_covered: booleanString,
});

export const sellerRowSchema = z.object({
  external_id: z.string().min(1),
  full_name: z.string().min(3),
  email: z.email(),
  phone: optionalText,
  referral_code: z.string().min(2),
  team_code: optionalText,
  status: z.enum(["ACTIVE", "INACTIVE"]).default("ACTIVE"),
});

export const legacyContractRowSchema = z.object({
  external_contract_number: z.string().min(1),
  holder_external_id: z.string().min(1),
  contract_date: isoDate,
  status: z.enum(["ACTIVE", "SUSPENDED", "CANCELLED", "COMPLETED"]),
  adhesion_total_cents: centsString,
  maintenance_cents: centsString,
  next_due_date: optionalDate,
  document_file_name: optionalText,
});

export const openBalanceRowSchema = z.object({
  external_contract_number: z.string().min(1),
  invoice_number: z.string().min(1),
  due_date: isoDate,
  amount_cents: centsString,
  status: z.enum(["OPEN", "OVERDUE", "PARTIALLY_PAID", "PAID", "CANCELLED"]),
});

export const counterpartyRowSchema = z
  .object({
    external_id: z.string().min(1),
    party_type: z.enum(["PERSON", "LEGAL_ENTITY"]),
    display_name: z.string().min(2),
    legal_name: optionalText,
    trade_name: optionalText,
    identifier_type: z.enum(["CPF", "CNPJ"]),
    identifier: z.string().regex(/^(\d{11}|\d{14})$/),
    billing_phone: z.preprocess(
      emptyToUndefined,
      z
        .string()
        .regex(/^\d{10,13}$/)
        .optional(),
    ),
    billing_email: z.preprocess(emptyToUndefined, z.email().optional()),
    status: z.enum(["ACTIVE", "INACTIVE", "BLOCKED"]).default("ACTIVE"),
  })
  .superRefine((row, context) => {
    if (row.party_type === "PERSON" && row.identifier_type !== "CPF") {
      context.addIssue({
        code: "custom",
        path: ["identifier_type"],
        message: "Pessoa física deve usar CPF.",
      });
    }
    if (row.party_type === "LEGAL_ENTITY" && row.identifier_type !== "CNPJ") {
      context.addIssue({
        code: "custom",
        path: ["identifier_type"],
        message: "Pessoa jurídica deve usar CNPJ.",
      });
    }
    if (!row.billing_phone && !row.billing_email) {
      context.addIssue({
        code: "custom",
        path: ["billing_phone"],
        message: "Informe telefone ou e-mail para cobrança e segunda via.",
      });
    }
  });

export const vehicleRowSchema = z.object({
  asset_code: z.string().min(1),
  name: z.string().min(2),
  status: z.enum(["AVAILABLE", "RESERVED", "SOLD", "LEASED", "RENTED", "MAINTENANCE", "INACTIVE"]),
  plate: z.preprocess(
    emptyToUndefined,
    z
      .string()
      .regex(/^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$/)
      .optional(),
  ),
  renavam: optionalText,
  chassis: optionalText,
  make: z.string().min(1),
  model: z.string().min(1),
  trim: optionalText,
  manufacture_year: z.coerce.number().int().min(1900).max(2200),
  model_year: z.coerce.number().int().min(1900).max(2200),
  color: optionalText,
  fuel: optionalText,
  usage_type: z.enum(["STOCK", "PRIVATE", "RIDE_HAILING", "OTHER"]),
  mileage: z.coerce.number().int().nonnegative(),
  acquisition_date: optionalDate,
  acquisition_cost_cents: optionalMoney,
  current_value_cents: optionalMoney,
});

export const propertyRowSchema = z.object({
  asset_code: z.string().min(1),
  name: z.string().min(2),
  status: z.enum(["AVAILABLE", "RESERVED", "SOLD", "LEASED", "RENTED", "MAINTENANCE", "INACTIVE"]),
  property_type: z.enum(["HOUSE", "APARTMENT", "COMMERCIAL", "LAND", "WAREHOUSE", "OTHER"]),
  street: z.string().min(1),
  number: optionalText,
  complement: optionalText,
  neighborhood: z.string().min(1),
  city: z.string().min(1),
  state: z.string().length(2),
  postal_code: optionalText,
  registry: optionalText,
  area_square_meters: optionalText,
  bedrooms: optionalInteger,
  bathrooms: optionalInteger,
  parking_spaces: optionalInteger,
  furnished: booleanString,
  acquisition_date: optionalDate,
  acquisition_cost_cents: optionalMoney,
  current_value_cents: optionalMoney,
});

export const vehicleSaleRowSchema = z
  .object({
    agreement_number: z.string().min(1),
    asset_code: z.string().min(1),
    counterparty_external_id: z.string().min(1),
    seller_external_id: optionalText,
    sale_mode: z.enum(["CASH", "INSTALLMENT"]),
    sale_price_cents: centsString,
    down_payment_cents: centsString,
    financed_principal_cents: centsString,
    installment_count: z.coerce.number().int().positive(),
    first_due_date: isoDate,
    frequency: z.enum(["ONCE", "WEEKLY", "MONTHLY"]),
    late_fee_basis_points: z.coerce.number().int().min(0).max(10000),
    daily_interest_basis_points: z.coerce.number().int().nonnegative(),
    grace_days: z.coerce.number().int().nonnegative(),
    status: z.enum([
      "DRAFT",
      "AWAITING_SIGNATURE",
      "ACTIVE",
      "OVERDUE",
      "SUSPENDED",
      "COMPLETED",
      "TERMINATED",
      "CANCELLED",
    ]),
  })
  .superRefine((row, context) => {
    const sale = BigInt(row.sale_price_cents);
    const down = BigInt(row.down_payment_cents);
    const financed = BigInt(row.financed_principal_cents);
    if (down + financed > sale) {
      context.addIssue({
        code: "custom",
        path: ["financed_principal_cents"],
        message: "Entrada + principal financiado não pode ultrapassar o preço.",
      });
    }
    if (row.sale_mode === "CASH" && row.installment_count !== 1) {
      context.addIssue({
        code: "custom",
        path: ["installment_count"],
        message: "Venda à vista deve possuir uma parcela.",
      });
    }
  });

export const propertyLeaseRowSchema = z.object({
  agreement_number: z.string().min(1),
  asset_code: z.string().min(1),
  counterparty_external_id: z.string().min(1),
  monthly_rent_cents: centsString,
  security_deposit_cents: centsString,
  guarantee_type: z.enum(["NONE", "DEPOSIT", "GUARANTOR", "INSURANCE"]),
  starts_at: isoDate,
  ends_at: optionalDate,
  due_day: z.coerce.number().int().min(1).max(28),
  adjustment_mode: z.enum(["FIXED", "INDEX", "MANUAL"]),
  adjustment_reference: optionalText,
  late_fee_basis_points: z.coerce.number().int().min(0).max(10000),
  daily_interest_basis_points: z.coerce.number().int().nonnegative(),
  status: z.enum([
    "DRAFT",
    "AWAITING_SIGNATURE",
    "ACTIVE",
    "OVERDUE",
    "SUSPENDED",
    "COMPLETED",
    "TERMINATED",
    "CANCELLED",
  ]),
});

export const vehicleRentalRowSchema = z.object({
  agreement_number: z.string().min(1),
  asset_code: z.string().min(1),
  counterparty_external_id: z.string().min(1),
  driver_external_id: z.string().min(1),
  rental_frequency: z.enum(["DAILY", "WEEKLY", "MONTHLY"]),
  rental_amount_cents: centsString,
  security_deposit_cents: centsString,
  starts_at: isoDate,
  ends_at: optionalDate,
  due_day: z.coerce.number().int().min(1).max(28),
  start_mileage: z.coerce.number().int().nonnegative(),
  mileage_limit_per_period: optionalInteger,
  excess_mileage_amount_cents: optionalMoney,
  maintenance_responsibility: z.enum(["OWNER", "DRIVER", "SHARED"]),
  insurance_responsibility: z.enum(["OWNER", "DRIVER", "SHARED"]),
  traffic_fine_responsibility: z.enum(["OWNER", "DRIVER", "SHARED"]),
  ride_hailing_platform: optionalText,
  status: z.enum([
    "DRAFT",
    "AWAITING_SIGNATURE",
    "ACTIVE",
    "OVERDUE",
    "SUSPENDED",
    "COMPLETED",
    "TERMINATED",
    "CANCELLED",
  ]),
});

export const assetReceivableRowSchema = z.object({
  agreement_number: z.string().min(1),
  sequence: z.coerce.number().int().positive(),
  due_date: isoDate,
  original_amount_cents: centsString,
  paid_amount_cents: centsString,
  correction_cents: signedCentsString,
  status: z.enum([
    "PLANNED",
    "OPEN",
    "PARTIALLY_PAID",
    "PAID",
    "OVERDUE",
    "CANCELLED",
    "RENEGOTIATED",
  ]),
  source_invoice_number: optionalText,
});

export const importSchemas = {
  customers: customerRowSchema,
  dependents: dependentRowSchema,
  sellers: sellerRowSchema,
  "legacy-contracts": legacyContractRowSchema,
  "open-balances": openBalanceRowSchema,
  counterparties: counterpartyRowSchema,
  vehicles: vehicleRowSchema,
  properties: propertyRowSchema,
  "vehicle-sales": vehicleSaleRowSchema,
  "property-leases": propertyLeaseRowSchema,
  "vehicle-rentals": vehicleRentalRowSchema,
  "asset-open-receivables": assetReceivableRowSchema,
} as const;

export type ImportType = keyof typeof importSchemas;
export type CustomerRow = z.infer<typeof customerRowSchema>;
export type DependentRow = z.infer<typeof dependentRowSchema>;
export type SellerRow = z.infer<typeof sellerRowSchema>;

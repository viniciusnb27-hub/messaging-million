import { z } from "zod";

const serverEnvSchema = z.object({
  APP_ENV: z.enum(["development", "test", "staging", "production"]).default("development"),
  APP_URL: z.url().default("http://localhost:5173"),
  API_URL: z.url().default("http://localhost:8787"),
  SUPABASE_URL: z.url(),
  SUPABASE_ANON_KEY: z.string().min(1),
  SUPABASE_SERVICE_ROLE_KEY: z.string().min(1),
  DATA_ENCRYPTION_KEY: z.string().min(16),
  PUBLIC_PAYMENT_SECURITY_PEPPER: z.string().min(16),
  INTERNAL_API_HMAC_SECRET: z.string().min(8),
  EVA_WEBHOOK_SECRET: z.string().min(8),
  PAGLOG_MODE: z.enum(["fake", "sandbox", "production"]).default("fake"),
  PAGLOG_BASE_URL: z.string().optional(),
  PAGLOG_API_KEY: z.string().optional(),
  PAGLOG_WEBHOOK_SECRET: z.string().optional(),
  MOBIMEDICAL_MODE: z.enum(["fake", "sandbox", "production"]).default("fake"),
  MOBIMEDICAL_BASE_URL: z.string().optional(),
  MOBIMEDICAL_API_KEY: z.string().optional(),
  MOBIMEDICAL_WEBHOOK_SECRET: z.string().optional(),
  SIGNATURE_MODE: z.enum(["fake", "sandbox", "production"]).default("fake"),
  SIGNATURE_BASE_URL: z.string().optional(),
  SIGNATURE_API_KEY: z.string().optional(),
  SIGNATURE_WEBHOOK_SECRET: z.string().optional(),
});

export type ServerEnv = z.infer<typeof serverEnvSchema>;

export function parseServerEnv(input: Record<string, string | undefined>): ServerEnv {
  const parsed = serverEnvSchema.parse(input);

  if (parsed.PAGLOG_MODE !== "fake") {
    if (!parsed.PAGLOG_BASE_URL || !parsed.PAGLOG_API_KEY || !parsed.PAGLOG_WEBHOOK_SECRET) {
      throw new Error("Paglog real/sandbox requires base URL, API key and webhook secret.");
    }
  }

  if (parsed.MOBIMEDICAL_MODE !== "fake") {
    if (
      !parsed.MOBIMEDICAL_BASE_URL ||
      !parsed.MOBIMEDICAL_API_KEY ||
      !parsed.MOBIMEDICAL_WEBHOOK_SECRET
    ) {
      throw new Error("MobiMedical real/sandbox requires complete configuration.");
    }
  }

  if (parsed.SIGNATURE_MODE !== "fake") {
    if (
      !parsed.SIGNATURE_BASE_URL ||
      !parsed.SIGNATURE_API_KEY ||
      !parsed.SIGNATURE_WEBHOOK_SECRET
    ) {
      throw new Error("Signature provider requires complete configuration.");
    }
  }

  return parsed;
}

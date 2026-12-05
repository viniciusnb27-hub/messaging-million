import { z } from "https://esm.sh/zod@4.4.3";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { configuredPatientBrowserOrigins } from "../_shared/patient-browser-origins.ts";

const neutral = { accepted: true };
const allowedBrowserOrigins = new Set([
  ...configuredPatientBrowserOrigins(),
  "http://localhost:5173",
  "http://127.0.0.1:5173",
]);
const identitySchema = z
  .object({
    action: z.literal("confirm_identity"),
    challenge: z.string().trim().max(160),
    cpf: z.string().trim().min(11).max(32),
  })
  .strict();
const bodySchema = z.union([
  identitySchema,
  identitySchema.extend({ action: z.literal("confirm_initial_identity") }),
  z
    .object({
      action: z.enum(["initial_session", "initial_logout"]),
      challenge: z.string().trim().max(160),
    })
    .strict(),
  z
    .object({
      action: z.literal("initial_pin"),
      challenge: z.string().trim().max(160),
      fullName: z.string().trim().min(3).max(120),
      pin: z.string().regex(/^\d{4}$/),
      confirmation: z.string().regex(/^\d{4}$/),
      consentAccepted: z.literal(true),
    })
    .strict(),
  z
    .object({
      action: z.literal("initial_unlock"),
      challenge: z.string().trim().max(160),
      pin: z.string().regex(/^\d{4}$/),
    })
    .strict(),
]);

async function readHandoffBody(request: Request): Promise<z.infer<typeof bodySchema>> {
  const contentLength = Number(request.headers.get("content-length") ?? 0);
  if (contentLength > 4_096) throw new Error("payload_too_large");
  const raw = await request.text();
  if (new TextEncoder().encode(raw).byteLength > 4_096) throw new Error("payload_too_large");
  const parsed = JSON.parse(raw) as unknown;
  const result = bodySchema.safeParse(parsed);
  if (!result.success) throw new Error("invalid_payload");
  return result.data;
}

function createServiceClient() {
  const url = Deno.env.get("SUPABASE_URL")?.trim();
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  if (!url || !key) throw new Error("missing_configuration");
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

function decodeBase64Url(value: string): Uint8Array | null {
  if (!/^[A-Za-z0-9_-]{42,44}$/.test(value)) return null;
  try {
    const padded =
      value.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((value.length + 3) % 4);
    const binary = atob(padded);
    return Uint8Array.from(binary, (char) => char.charCodeAt(0));
  } catch {
    return null;
  }
}

function encodeBase64Url(bytes: ArrayBuffer): string {
  const binary = String.fromCharCode(...new Uint8Array(bytes));
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function validUuid(value: string): boolean {
  return /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value);
}

async function hmacSignature(value: string): Promise<string | null> {
  const secret = Deno.env.get("EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET")?.trim();
  if (!secret) return null;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return encodeBase64Url(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value)));
}

async function validChallengeSignature(challengeId: string, signature: string): Promise<boolean> {
  if (!validUuid(challengeId)) return false;
  const supplied = decodeBase64Url(signature);
  const expected = await hmacSignature(challengeId);
  if (!supplied || !expected) return false;
  const expectedBytes = decodeBase64Url(expected);
  if (!expectedBytes || supplied.length !== expectedBytes.length) return false;
  let mismatch = 0;
  for (let index = 0; index < supplied.length; index += 1)
    mismatch |= supplied[index] ^ expectedBytes[index];
  return mismatch === 0;
}

function corsHeaders(request: Request): HeadersInit {
  const origin = request.headers.get("origin")?.replace(/\/$/, "");
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
  };
  if (origin && allowedBrowserOrigins.has(origin)) headers["Access-Control-Allow-Origin"] = origin;
  return headers;
}

function preflight(request: Request): Response | null {
  if (request.method !== "OPTIONS") return null;
  const origin = request.headers.get("origin")?.replace(/\/$/, "");
  if (!origin || !allowedBrowserOrigins.has(origin)) {
    return new Response(null, { status: 403, headers: corsHeaders(request) });
  }
  return new Response(null, { status: 204, headers: corsHeaders(request) });
}

function response(request: Request, status: number, body: unknown): Response {
  const headers = new Headers({
    ...corsHeaders(request),
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
  });
  return new Response(JSON.stringify(body), { status, headers });
}

function neutralResponse(request: Request, handoffToken?: string): Response {
  // A Supabase Edge response cannot set a cookie for the separate patient
  // hostname.  Return the short-lived opaque token only after redemption; the
  // patient UI must retain it in sessionStorage only, never in a URL, log, or
  // persistent browser storage.  A same-origin cookie requires a patient-host
  // proxy/backend and is intentionally outside this Edge contract.
  return response(request, 202, handoffToken ? { ...neutral, handoffToken } : neutral);
}

function neutralErrorResponse(request: Request): Response {
  return response(request, 202, neutral);
}

Deno.serve(async (request) => {
  const options = preflight(request);
  if (options) return options;
  if (request.method !== "POST") return neutralResponse(request);

  try {
    const body = await readHandoffBody(request);
    const [challengeId, signature, ...extra] = body.challenge.split(".");
    if (
      !challengeId ||
      !signature ||
      extra.length ||
      !(await validChallengeSignature(challengeId, signature))
    ) {
      return neutralResponse(request);
    }

    const service = createServiceClient();
    if (body.action !== "confirm_identity") {
      if (body.action === "initial_pin" && body.pin !== body.confirmation)
        return neutralResponse(request);
      const action =
        body.action === "confirm_initial_identity"
          ? "redeem"
          : body.action.slice("initial_".length);
      const payload: Record<string, unknown> =
        body.action === "confirm_initial_identity"
          ? { challenge_id: challengeId, cpf_digits: body.cpf }
          : { handoff_id: challengeId };
      if ("pin" in body) {
        const pinSignature = await hmacSignature(
          `eva:patient-initial-pin:v1:${challengeId}:${body.pin}`,
        );
        const pinBytes = pinSignature ? decodeBase64Url(pinSignature) : null;
        if (!pinBytes) return neutralResponse(request);
        payload.pin_hash = [...pinBytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
      }
      if (body.action === "initial_pin") payload.full_name = body.fullName;
      const { data, error } = await service.rpc("eva_patient_limited_first_access_command", {
        p_action: action,
        p_payload: payload,
      });
      if (error || !data || typeof data !== "object" || data.accepted !== true)
        return neutralResponse(request);
      if (body.action === "confirm_initial_identity") {
        if (typeof data.handoffId !== "string" || !validUuid(data.handoffId))
          return neutralResponse(request);
        const signatureForHandoff = await hmacSignature(data.handoffId);
        return signatureForHandoff
          ? neutralResponse(request, `${data.handoffId}.${signatureForHandoff}`)
          : neutralResponse(request);
      }
      // Quem já tem conta no portal vê "Entrar" em vez do cadastro (20261031240100).
      if (body.action === "initial_session") {
        const { data: account } = await service.rpc(
          "eva_patient_limited_first_access_has_account",
          { p_handoff_id: challengeId },
        );
        if (account && typeof account === "object" && account.hasAccount === true)
          return response(request, 202, { ...data, hasAccount: true });
      }
      return response(request, 202, data);
    }
    const { data, error } = await service.rpc("eva_patient_whatsapp_clinic_handoff_redeem", {
      p_challenge_id: challengeId,
      p_cpf_digits: body.cpf,
    });
    if (
      error ||
      !data ||
      typeof data !== "object" ||
      data.outcome !== "REDEEMED" ||
      typeof data.handoffId !== "string" ||
      !validUuid(data.handoffId)
    ) {
      return neutralResponse(request);
    }

    const signatureForHandoff = await hmacSignature(data.handoffId);
    if (!signatureForHandoff) return neutralResponse(request);
    return neutralResponse(request, `${data.handoffId}.${signatureForHandoff}`);
  } catch {
    return neutralErrorResponse(request);
  }
});

import { readFileSync } from "node:fs";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { PatientAccountDeletionPage } from "@/components/patient/PatientAccountDeletionPage";
import {
  EVA_PATIENT_HOST,
  isEvaPatientAppPath,
  patientHostRequestDecision,
} from "@/lib/patient-host";
import { createPatientWellKnownResponse } from "@/lib/patient-well-known-server";

const FP = Array.from({ length: 32 }, (_, i) => i.toString(16).padStart(2, "0").toUpperCase()).join(
  ":",
);
const env = {
  EVA_APPLE_APP_ID: "ABCDE12345.br.com.mobimedical.app",
  EVA_ANDROID_SHA256_FINGERPRINTS: FP,
};
const get = (path: string, host = EVA_PATIENT_HOST, method = "GET") =>
  new Request(`https://${host}${path}`, { method, headers: { host } });

describe("patient app-link well-known files", () => {
  it("allows both paths on the patient host only", () => {
    for (const p of ["/.well-known/apple-app-site-association", "/.well-known/assetlinks.json"]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, p)).toBe("allow");
    }
    expect(patientHostRequestDecision(EVA_PATIENT_HOST, "/.well-known/other")).toBe("deny");
  });

  it("serves the Apple association from env, keeping the WhatsApp first-access links on the web", async () => {
    const res = createPatientWellKnownResponse(get("/.well-known/apple-app-site-association"), env);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("application/json");
    const body = await res.json();
    expect(body.applinks.details[0].appIDs).toEqual([env.EVA_APPLE_APP_ID]);
    expect(body.applinks.details[0].components.map((c: Record<string, string>) => c["/"])).toEqual([
      "/proposta/*",
      "/cliente/saude",
    ]);
  });

  it("serves assetlinks from env", async () => {
    const res = createPatientWellKnownResponse(get("/.well-known/assetlinks.json"), env);
    const body = await res.json();
    expect(body[0].target.package_name).toBe("br.com.mobimedical.app");
    expect(body[0].target.sha256_cert_fingerprints).toEqual([FP]);
  });

  it("is 404 without or with malformed env, and for other hosts or methods", async () => {
    expect(
      createPatientWellKnownResponse(get("/.well-known/apple-app-site-association"), {}).status,
    ).toBe(404);
    expect(createPatientWellKnownResponse(get("/.well-known/assetlinks.json"), {}).status).toBe(
      404,
    );
    expect(
      createPatientWellKnownResponse(get("/.well-known/assetlinks.json"), {
        EVA_ANDROID_SHA256_FINGERPRINTS: "abc",
      }).status,
    ).toBe(404);
    expect(
      createPatientWellKnownResponse(get("/.well-known/assetlinks.json", "evil.example"), env)
        .status,
    ).toBe(404);
    expect(
      createPatientWellKnownResponse(
        get("/.well-known/assetlinks.json", EVA_PATIENT_HOST, "POST"),
        env,
      ).status,
    ).toBe(405);
  });
});

describe("public account deletion page", () => {
  it("is a patient-host path and explains retention, app and support channels", () => {
    expect(isEvaPatientAppPath("/excluir-conta")).toBe(true);
    const html = renderToStaticMarkup(<PatientAccountDeletionPage />);
    expect(html).toContain("Excluir minha conta");
    expect(html).toContain("Um valor em aberto nunca impede a exclusão");
    expect(html).toContain("Pelo site");
    expect(html).toContain("ficam guardados por 20 anos");
    // Valid with the flag off: the page cannot promise an immediate deletion.
    expect(html).toContain("sua conta continua ativa");
    expect(html).not.toContain("na hora");
    expect(html).toContain("20 anos");
    expect(html).toContain("anonimizados");
    expect(html).not.toContain("dispositivos");
    expect(html).toContain("wa.me/");
    expect(html).toContain("mailto:");
  });

  it("is routed in App.tsx", () => {
    expect(readFileSync("src/App.tsx", "utf8")).toContain("PatientAccountDeletionPage");
  });
});

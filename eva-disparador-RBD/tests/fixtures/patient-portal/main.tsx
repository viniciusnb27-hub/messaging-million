// Local visual fixture only: no remote client, patient data, or provider calls.
//
// "/"              -> legacy portal (Supabase connector simulated in ./supabase.ts)
// any other path   -> the native patient host tree (PatientAuthProvider +
//                     PatientNativeRoutes) with the BFF answered by ./native-fetch.ts.
//                     Pick a state with ?s=<scenario> (kept for the tab session),
//                     e.g. /login?s=anon, /cliente/saude?s=trial, ?s=paid, ?s=none,
//                     ?s=overdue, ?s=account-only, ?s=error, ?s=dependent, ?s=proposal,
//                     ?s=privacy, ?s=terms, ?s=loading, /login?s=locked, ?s=pinless,
//                     ?s=phone (phone enrollment), ?s=pix (Gerar PIX), ?s=remembered
//                     (paid consent already recorded on this browser).
// "/planos"        -> the public plans page (catalogue from ./native-fetch.ts;
//                     /planos?planos=erro shows the error state).
// "/login?cadastro=1&s=signup" -> the sign-up wizard, walked end to end (any
//                     6-digit code and PIN), ending on the home with the first
//                     free consultation (?s=trial-signup opens that home directly).
// "/cadastro-passos?passo=<step>" -> one step of the sign-up wizard, filled in:
//                     kind, company (&tipo=empresa), name, cpf, phone, review,
//                     code, pin, privacy, terms, done.
import React from "react";
import { createRoot } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import ClientHealthPortalPage from "../../../src/pages/ClientHealthPortalPage";
import { PatientAuthProvider } from "../../../src/hooks/usePatientAuth";
import { PatientNativeRoutes } from "../../../src/components/patient/PatientNativeAuth";
import { PatientPrivacyPolicyPage } from "../../../src/components/patient/PatientPrivacyPolicy";
import { PatientTermsOfUsePage } from "../../../src/components/patient/PatientTermsOfUse";
import { PatientPublicPlansPage } from "../../../src/components/patient/PatientPublicPlansPage";
import { PatientAuthLayout } from "../../../src/components/patient/PatientAuthLayout";
import PatientSignupWizard from "../../../src/components/patient/PatientSignupWizard";
import type { PatientSignupStep } from "../../../src/lib/patient-signup-wizard";
import { fixtureScenario, installPatientFetchFixture } from "./native-fetch";
import "../../../src/styles.css";

const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
const root = createRoot(document.getElementById("root")!);
document.documentElement.classList.add("light");

if (window.location.pathname === "/") {
  window.localStorage.setItem("eva:selected-empresa:visual-fixture", "fixture-company");
  root.render(
    <MemoryRouter>
      <QueryClientProvider client={client}>
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
} else if (window.location.pathname === "/cadastro-passos") {
  const params = new URLSearchParams(window.location.search);
  const step = (params.get("passo") ?? "kind") as PatientSignupStep;
  const company = params.get("tipo") === "empresa";
  // Steps after the code need the account just created (signed in, no PIN yet).
  const signedIn = ["pin", "privacy", "terms", "done"].includes(step);
  installPatientFetchFixture(signedIn ? "signup-session" : "anon");
  const noop = () => undefined;
  root.render(
    <React.StrictMode>
      <QueryClientProvider client={client}>
        <PatientAuthProvider legacy={<p>Modo legado</p>}>
          <PatientAuthLayout>
            <main className="patient-auth-main patient-auth-main-flush">
              <PatientSignupWizard
                onCancel={noop}
                onExistingAccess={noop}
                onStarted={noop}
                onFinished={noop}
                onPinCodeExpired={noop}
                preview={{
                  step,
                  kind: company ? "company" : "person",
                  fullName: step === "name" ? "" : "Maria Exemplo",
                  cpf: ["name", "cpf"].includes(step) ? "" : "52998224725",
                  phone: ["name", "cpf", "phone"].includes(step) ? "" : "41999998888",
                  consent: false,
                }}
              />
            </main>
          </PatientAuthLayout>
        </PatientAuthProvider>
      </QueryClientProvider>
    </React.StrictMode>,
  );
} else {
  const scenario = fixtureScenario();
  installPatientFetchFixture(scenario);
  // Same key the portal writes after the server recorded the paid consent.
  const consentKey = "mobimedical-pa-consent:patient-clinic-paid-pa-v1:visual-fixture";
  if (scenario === "remembered") window.localStorage.setItem(consentKey, "accepted");
  else window.localStorage.removeItem(consentKey);
  // The real App renders these two public pages outside the session tree.
  const page =
    window.location.pathname === "/privacidade" ? (
      <PatientPrivacyPolicyPage />
    ) : window.location.pathname === "/termos" ? (
      <PatientTermsOfUsePage />
    ) : window.location.pathname === "/planos" ? (
      <PatientPublicPlansPage />
    ) : (
      <QueryClientProvider client={client}>
        <PatientAuthProvider legacy={<p>Modo legado</p>}>
          <PatientNativeRoutes />
        </PatientAuthProvider>
      </QueryClientProvider>
    );
  root.render(<React.StrictMode>{page}</React.StrictMode>);
}

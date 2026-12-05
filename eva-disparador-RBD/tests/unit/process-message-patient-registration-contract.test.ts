import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");

describe("process-message patient registration handoff contract", () => {
  it("keeps the handoff behind legacy-marker sanitization", () => {
    expect(source.indexOf("aiResponse = redirectLegacyClinicAction(aiResponse)")).toBeLessThan(
      source.indexOf("parseWhatsAppPatientRegistrationHandoff(aiResponse)"),
    );
  });

  it("uses the fixed helper rather than legacy clinic/provider routes", () => {
    expect(source).toContain("whatsappPatientRegistrationHandoffCopy()");
    expect(source).toContain("OPEN_EVA_PATIENT_REGISTRATION");
    const handoffBlock = source.slice(
      source.indexOf("patientRegistrationHandoff.requested"),
      source.indexOf("// This marker is intentionally handled outside the legacy clinic flow."),
    );
    expect(handoffBlock).not.toContain("registration_link");
    expect(handoffBlock).not.toContain("mobmedical.");
  });

  it("does not place the handoff inside the legacy provider-effect switch", () => {
    const handoff = source.indexOf("patientRegistrationHandoff.requested");
    const legacyCreate = source.indexOf("const requestedClinicAccount");
    expect(handoff).toBeGreaterThan(-1);
    expect(handoff).toBeLessThan(legacyCreate);
  });

  it("routes each receptive sales turn through the deterministic planner", () => {
    // Comportamento coberto por tests/unit/spin-funnel-conversations.test.ts e
    // tests/unit/receptive-sales-turn.test.ts (lead de anúncio: ad-lead-conversations.test.ts);
    // aqui só a ordem no código.
    const planner = source.indexOf("receptiveTurn = planAdLeadTurn(");
    expect(planner).toBeGreaterThan(-1);
    expect(planner).toBeLessThan(
      source.indexOf("if (appointmentContext) systemPrompt += appointmentContext;"),
    );
    const forced = source.indexOf("aiResponse = applyForcedMarker(aiResponse, forced);");
    expect(forced).toBeGreaterThan(
      source.indexOf("aiResponse = redirectLegacyClinicAction(aiResponse)"),
    );
    expect(forced).toBeLessThan(
      source.indexOf("parseWhatsAppPatientRegistrationHandoff(aiResponse)"),
    );
  });

  it("teaches the receptive sales agent to send the link when the customer wants to buy", () => {
    const block = source.slice(
      source.indexOf("const campaignSalesHandoff"),
      source.indexOf("if (hasTranscribedAudio(history))"),
    );
    expect(block).toContain("aceitar a primeira consulta grátis ou quiser contratar um plano");
    expect(block).not.toContain("if (campaignSalesHandoff)");
    expect(block).not.toContain("não prometa link");
  });
});

// @vitest-environment jsdom
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { describe, expect, it } from "vitest";
import { PatientWhatsAppFloat } from "@/components/patient/PatientWhatsAppFloat";
import { patientWhatsAppFloatUrl } from "@/lib/mobimedical-contact";

describe("floating WhatsApp button of the patient host", () => {
  it("links to the owner's number with a fixed greeting per area", () => {
    const login = new URL(patientWhatsAppFloatUrl("/login"));
    expect(login.origin + login.pathname).toBe("https://wa.me/554197264160");
    expect(login.searchParams.get("text")).toBe(
      "Olá! Preciso de ajuda para entrar ou me cadastrar no Portal MobiMedical.",
    );
    const portal = new URL(patientWhatsAppFloatUrl("/cliente/saude"));
    expect(portal.searchParams.get("text")).toBe(
      "Olá! Sou paciente MobiMedical e preciso de ajuda no portal.",
    );
  });

  it("renders a safe external link on every route", () => {
    for (const path of ["/login", "/cliente/saude", "/termos"]) {
      const { unmount } = render(
        <MemoryRouter initialEntries={[path]}>
          <PatientWhatsAppFloat />
        </MemoryRouter>,
      );
      const link = screen.getByRole("link", { name: /WhatsApp/ });
      expect(link.getAttribute("href")).toContain("https://wa.me/554197264160?text=");
      expect(link.getAttribute("target")).toBe("_blank");
      expect(link.getAttribute("rel")).toBe("noopener noreferrer");
      unmount();
    }
  });
});

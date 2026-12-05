import { describe, expect, it } from "vitest";
import { createContractPackage } from "../src/package.js";

describe("contract package", () => {
  it("creates independent documents for combo", () => {
    const documents = createContractPackage(
      {
        packageId: "pkg",
        contractNumber: "CON-1",
        generatedAt: "2026-09-20T00:00:00Z",
        templateVersion: 1,
        organization: { legalName: "Empresa", tradeName: "Marca" },
        holder: { fullName: "Cliente", roles: ["PRIMARY_HOLDER"] },
        members: [],
        products: [
          { code: "FUNERAL", name: "Funeral", status: "PENDING" },
          { code: "TELEMEDICINE", name: "Telemedicina", status: "PENDING" },
        ],
        benefits: [],
        pricing: {
          currency: "BRL",
          lines: [],
          firstCycleCents: "10000",
          recurringCents: "5000",
        },
        payment: {},
        privacy: { noticeVersion: "1", sharingWith: ["Paglog", "MobiMedical"] },
        legalTextStatus: "DRAFT",
        legalClauses: {},
      },
      {
        summary: "<h1>{{contractNumber}}</h1>",
        funeral: "<p>Funeral</p>",
        telemedicine: "<p>Telemedicina</p>",
        privacy: "<p>Privacidade</p>",
      },
    );
    expect(documents.map((item) => item.code)).toEqual([
      "CONTRACT_SUMMARY",
      "FUNERAL_TERM",
      "TELEMEDICINE_TERM",
      "PRIVACY_NOTICE",
    ]);
  });
});

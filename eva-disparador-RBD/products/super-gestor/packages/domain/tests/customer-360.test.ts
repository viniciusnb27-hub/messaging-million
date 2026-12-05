import { describe, expect, it } from "vitest";
import {
  CUSTOMER_ACCESS_STATUSES,
  CUSTOMER_BENEFIT_STATUSES,
  CUSTOMER_CONTRACT_STATUSES,
  CUSTOMER_ORIGINS,
  CUSTOMER_REGISTRATION_STATUSES,
  scoreDuplicateCandidates,
} from "../src/customer-360.js";

describe("customer 360", () => {
  it("flags identical document as auto link", () => {
    const result = scoreDuplicateCandidates(
      { id: "1", kind: "PERSON", displayName: "José da Silva", identifierHash: "x" },
      { id: "2", kind: "PERSON", displayName: "Jose da Silva", identifierHash: "x" },
    );
    expect(result.recommendation).toBe("AUTO_LINK");
  });

  it("keeps registration, contract, access and benefit lifecycles independent", () => {
    expect(CUSTOMER_ORIGINS).toEqual(["PREEXISTING", "NEW_ACQUISITION"]);
    expect(CUSTOMER_REGISTRATION_STATUSES).toContain("REGISTERED");
    expect(CUSTOMER_CONTRACT_STATUSES).toContain("NOT_CONTRACTED");
    expect(CUSTOMER_ACCESS_STATUSES).toContain("NOT_STARTED");
    expect(CUSTOMER_BENEFIT_STATUSES).toContain("NOT_ACTIVATED");
  });
});

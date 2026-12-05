import { describe, expect, it } from "vitest";
import { duplicateMatchLabel, visibleLeadIdentities } from "@/components/crm/identity-display";
import type { LeadIdentity } from "@/components/crm/types";

function identity(kind: LeadIdentity["kind"], canonical_value: string): LeadIdentity {
  return {
    id: `${kind}-${canonical_value}`,
    kind,
    canonical_value,
    display_value: null,
    verified_at: null,
    first_seen_at: "2026-10-21T00:00:00Z",
    last_seen_at: "2026-10-21T00:00:00Z",
  };
}

describe("CRM identity display", () => {
  it("shows a phone once when the legacy and canonical identities are the same number", () => {
    const visible = visibleLeadIdentities([
      identity("phone", "5541999990000"),
      identity("phone_br", "5541999990000"),
      identity("email", "cliente@example.invalid"),
    ]);
    expect(visible.map((row) => row.kind)).toEqual(["phone_br", "email"]);
  });

  it("keeps a legacy phone that has no canonical twin (e.g. without 55 or the 9)", () => {
    const visible = visibleLeadIdentities([
      identity("phone", "4199990000"),
      identity("phone_br", "5541999990000"),
    ]);
    expect(visible).toHaveLength(2);
  });

  it("names every kind of duplicate match in Portuguese", () => {
    expect(duplicateMatchLabel(["phone", "phone_br"])).toBe("telefone");
    expect(duplicateMatchLabel(["email"])).toBe("e-mail");
    expect(duplicateMatchLabel(["cpf", "cnpj"])).toBe("CPF, CNPJ");
    expect(duplicateMatchLabel([])).toBe("contato");
  });
});

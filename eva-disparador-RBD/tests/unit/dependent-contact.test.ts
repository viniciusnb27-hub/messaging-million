import { describe, expect, it } from "vitest";
import {
  checkDependentContact,
  dependentContactMessage,
  dependentPhoneDigits,
} from "../../src/lib/dependent-contact";

describe("dependente exige CPF válido e celular", () => {
  it("accepts a valid CPF with a mobile phone and returns plain digits", () => {
    expect(checkDependentContact("529.982.247-25", "(41) 99234-5678")).toEqual({
      ok: true,
      cpf: "52998224725",
      phone: "41992345678",
    });
  });

  it("accepts +55, a missing 9 and the same phone as the holder", () => {
    expect(dependentPhoneDigits("+55 41 99234-5678")).toBe("41992345678");
    expect(dependentPhoneDigits("5541992345678")).toBe("41992345678");
    expect(dependentPhoneDigits("41 9234-5678")).toBe("41992345678");
    const holder = checkDependentContact("52998224725", "41992345678");
    const minor = checkDependentContact("11144477735", "41992345678");
    expect(holder.ok && minor.ok && holder.phone === minor.phone).toBe(true);
  });

  it("refuses a missing or invalid CPF first, with the message in Portuguese", () => {
    for (const cpf of ["", "123", "11111111111", "52998224724"]) {
      const result = checkDependentContact(cpf, "41992345678");
      expect(result).toMatchObject({ ok: false, code: "patient_dependent_cpf_invalid" });
      expect(result.ok === false && result.message).toBe(
        "Informe um CPF válido para o dependente (11 números).",
      );
    }
  });

  it("refuses a missing phone and tells the holder's phone can be reused", () => {
    for (const phone of ["", "   ", "()"]) {
      const result = checkDependentContact("52998224725", phone);
      expect(result).toMatchObject({ ok: false, code: "patient_dependent_phone_required" });
      expect(result.ok === false && result.message).toContain("celular do titular");
    }
  });

  it("refuses a landline and a number without DDD", () => {
    for (const phone of ["(41) 3234-5678", "99234-5678", "9234-5678"]) {
      expect(checkDependentContact("52998224725", phone)).toMatchObject({
        ok: false,
        code: "patient_dependent_phone_invalid",
      });
    }
  });

  it("maps only the database codes of this rule to a message", () => {
    expect(dependentContactMessage("patient_dependent_phone_required")).toContain("celular");
    expect(dependentContactMessage("patient_dependent_cpf_invalid")).toContain("CPF");
    expect(dependentContactMessage("patient_plan_slot_invalid")).toBeNull();
    expect(dependentContactMessage(null)).toBeNull();
  });
});

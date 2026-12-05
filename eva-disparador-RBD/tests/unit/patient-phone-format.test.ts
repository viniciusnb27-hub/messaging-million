import { describe, expect, it } from "vitest";
import {
  formatPatientPhone,
  patientPhoneCaretPosition,
  patientPhoneDigits,
} from "@/lib/patient-phone-format";

describe("patient phone display formatting", () => {
  it("formats 11-digit mobile and 10-digit legacy numbers without changing national digits", () => {
    expect(formatPatientPhone("41992345678")).toBe("(41) 99234-5678");
    expect(patientPhoneDigits("(41) 99234-5678")).toBe("41992345678");
    expect(formatPatientPhone("4192345678")).toBe("(41) 9234-5678");
    expect(patientPhoneDigits("4192345678")).toBe("4192345678");
  });

  it("accepts a pasted explicit +55 prefix and caps the national number at 11 digits", () => {
    expect(patientPhoneDigits("+55 (41) 99234-5678")).toBe("41992345678");
    expect(formatPatientPhone("+55 (41) 99234-5678")).toBe("(41) 99234-5678");
    expect(patientPhoneDigits("41992345678999")).toBe("41992345678");
  });

  it("reads 55 + DDD + number typed without + as the international form, digit by digit", () => {
    expect(patientPhoneDigits("5541992345678")).toBe("41992345678");
    expect(patientPhoneDigits("554192345678")).toBe("4192345678");
    // Typed one key at a time into the masked field.
    let field = "";
    for (const key of "5541992345678") field = formatPatientPhone(field + key);
    expect(patientPhoneDigits(field)).toBe("41992345678");
    expect(field).toBe("(41) 99234-5678");
    // DDD 55 (RS) with 11 digits stays as typed.
    expect(patientPhoneDigits("55991234567")).toBe("55991234567");
  });

  it("drops the national trunk 0 instead of the last digit", () => {
    expect(patientPhoneDigits("0 41 99234-5678")).toBe("41992345678");
    expect(patientPhoneDigits("041992345678")).toBe("41992345678");
    expect(formatPatientPhone("(041) 99234-5678")).toBe("(41) 99234-5678");
  });

  it("places caret by digit ordinal across mask punctuation", () => {
    expect(patientPhoneCaretPosition("(41) 99234-5678", 2)).toBe(5);
    expect(patientPhoneCaretPosition("(41) 99234-5678", 7)).toBe(11);
  });
});

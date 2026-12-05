import { describe, expect, it } from "vitest";
import {
  MOBIMEDICAL_RECEPTIVE_PHONE,
  MOBIMEDICAL_REGISTRATION_URL,
} from "@/lib/mobimedical-contact";

describe("MobiMedical approved receptive channel", () => {
  it("opens only the approved Chip02 with a generic registration message", () => {
    const url = new URL(MOBIMEDICAL_REGISTRATION_URL);
    expect(url.origin).toBe("https://wa.me");
    expect(url.pathname).toBe(`/5541997264473`);
    expect(MOBIMEDICAL_RECEPTIVE_PHONE).toBe("5541997264473");
    expect([...url.searchParams.keys()]).toEqual(["text"]);
    expect(url.searchParams.get("text")).toBe(
      "Olá! Quero me cadastrar na MobiMedical e criar meu acesso.",
    );
  });
});

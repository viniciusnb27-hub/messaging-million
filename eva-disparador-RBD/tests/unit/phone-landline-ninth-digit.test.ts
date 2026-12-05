import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { campaignReplyPhoneCandidates } from "../../supabase/functions/_shared/campaignReply.ts";
import {
  canonicalBrazilianWhatsAppPhone,
  canonicalPhone,
} from "../../supabase/functions/_shared/phone.ts";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

// CRM-03 (bateria 23/10): fixo com WhatsApp Business virava o celular de outra pessoa.
describe("Brazilian landline never gains the mobile ninth digit", () => {
  it.each([
    ["551133334444", "551133334444"],
    ["551123456789", "551123456789"],
    ["554132105555@s.whatsapp.net", "554132105555"],
    ["+55 (51) 5432-1000", "555154321000"],
  ])("keeps the landline %s", (raw, expected) => {
    expect(canonicalPhone(raw)).toBe(expected);
  });

  it.each([
    ["554788887777", "5547988887777"],
    ["551166665555", "5511966665555"],
    ["554199995316@s.whatsapp.net", "5541999995316"],
    ["5541999955316", "5541999955316"],
  ])("still completes the legacy mobile %s", (raw, expected) => {
    expect(canonicalPhone(raw)).toBe(expected);
  });

  it("does not offer a landline as a campaign match of a mobile and vice versa", () => {
    expect(campaignReplyPhoneCandidates("5511933334444")).not.toContain("551133334444");
    expect(campaignReplyPhoneCandidates("551133334444")).toEqual([
      "551133334444",
      "551133334444@s.whatsapp.net",
    ]);
    expect(campaignReplyPhoneCandidates("5547988887777")).toContain("554788887777");
  });

  it("keeps the strict WhatsApp sender fail-closed for a landline", () => {
    expect(canonicalBrazilianWhatsAppPhone("551133334444")).toBeNull();
    expect(canonicalBrazilianWhatsAppPhone("554788887777")).toBe("5547988887777");
  });

  it("uses the shared rule in process-message and followup-engine", async () => {
    for (const path of [
      "supabase/functions/process-message/index.ts",
      "supabase/functions/followup-engine/index.ts",
    ]) {
      const source = await readProjectFile(path);
      expect(source).toContain('import { canonicalPhone } from "../_shared/phone.ts";');
      expect(source).not.toMatch(/\.length === 12\)?\s*\n?\s*\??\s*\w+\.slice\(0, 4\) \+ "9"/);
      expect(source).not.toContain('slice(0, 4) + "9"');
    }
  });
});

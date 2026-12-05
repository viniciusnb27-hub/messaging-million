import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
const source = await readFile(resolve(process.cwd(), "src/pages/BlastDetailPage.tsx"), "utf8");
describe("blast detail device relation", () =>
  it("selects the unambiguous sent-device relation and surfaces failure", () => {
    expect(source).toContain("devices!blast_contacts_sent_device_id_fkey");
    expect(source).toContain("contactsQueryError");
    expect(source).toContain('role="alert"');
  }));

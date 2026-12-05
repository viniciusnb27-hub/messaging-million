import { describe, expect, it } from "vitest";
import { customerRowSchema } from "../src/schemas.js";
import { validateCsv } from "../src/validator.js";

describe("csv validator", () => {
  it("validates and detects duplicate external ids", () => {
    const csv = `external_id,full_name,cpf,email,phone
1,Cliente Um,12345678901,a@example.com,41999999999
1,Cliente Dois,12345678902,b@example.com,41999999998`;
    const result = validateCsv(csv, customerRowSchema, (row) => row.external_id);
    expect(result.errors).toHaveLength(0);
    expect(result.duplicates).toHaveLength(1);
  });
});

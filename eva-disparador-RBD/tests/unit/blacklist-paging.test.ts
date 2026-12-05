import { describe, expect, it } from "vitest";
import { readBlacklistRows } from "../../supabase/functions/_shared/blacklist";

function client(total: number) {
  const ranges: Array<[number, number]> = [];
  const filters: Array<[string, unknown]> = [];
  const query = {
    eq(column: string, value: unknown) {
      filters.push([column, value]);
      return query;
    },
    order: () => query,
    async range(from: number, to: number) {
      ranges.push([from, to]);
      const rows = [];
      for (let i = from; i <= Math.min(to, total - 1); i++) rows.push({ phone: `55119${i}` });
      return { data: rows, error: null };
    },
  };
  return { ranges, filters, db: { from: () => ({ select: () => query }) } };
}

describe("blacklist paging", () => {
  it("reads every entry past the 1,000-row page", async () => {
    const { db, ranges, filters } = client(2_345);
    const { data, error } = await readBlacklistRows(db, { user_id: "u1" });
    expect(error).toBeNull();
    expect(data).toHaveLength(2_345);
    expect(data?.at(-1)).toEqual({ phone: "551192344" });
    expect(ranges).toEqual([
      [0, 999],
      [1000, 1999],
      [2000, 2999],
    ]);
    expect(filters.every(([column, value]) => column === "user_id" && value === "u1")).toBe(true);
  });

  it("stops after one request when the list fits a page", async () => {
    const { db, ranges } = client(3);
    expect((await readBlacklistRows(db, { user_id: "u1" })).data).toHaveLength(3);
    expect(ranges).toHaveLength(1);
  });

  it("returns the error instead of a partial list", async () => {
    const failing = {
      from: () => ({
        select: () => {
          const q = {
            eq: () => q,
            order: () => q,
            range: async () => ({ data: null, error: { message: "boom" } }),
          };
          return q;
        },
      }),
    };
    expect(await readBlacklistRows(failing, { user_id: "u1" })).toEqual({
      data: null,
      error: { message: "boom" },
    });
  });
});

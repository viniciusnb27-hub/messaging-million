import { describe, expect, it } from "vitest";
import { fetchAllPages, fetchInChunks } from "../../src/lib/blasts/paged-fetch";

describe("fetchAllPages", () => {
  it("junta 2.500 linhas em 3 páginas de 1.000", async () => {
    const all = Array.from({ length: 2500 }, (_, i) => i);
    const calls: Array<[number, number]> = [];
    const { data, error } = await fetchAllPages<number>(async (from, to) => {
      calls.push([from, to]);
      return { data: all.slice(from, to + 1), error: null };
    });
    expect(error).toBeNull();
    expect(data).toHaveLength(2500);
    expect(calls).toEqual([
      [0, 999],
      [1000, 1999],
      [2000, 2999],
    ]);
  });
  it("devolve o erro e nenhuma linha parcial", async () => {
    const { data, error } = await fetchAllPages<number>(async (from) =>
      from === 0
        ? { data: Array.from({ length: 1000 }, (_, i) => i), error: null }
        : { data: null, error: new Error("x") },
    );
    expect(error).toBeTruthy();
    expect(data).toEqual([]);
  });
});

describe("fetchInChunks", () => {
  it("nunca passa de 200 ids por consulta", async () => {
    const ids = Array.from({ length: 450 }, (_, i) => `id${i}`);
    const sizes: number[] = [];
    const { data, error } = await fetchInChunks<string>(ids, async (chunk) => {
      sizes.push(chunk.length);
      return { data: chunk, error: null };
    });
    expect(error).toBeNull();
    expect(sizes).toEqual([200, 200, 50]);
    expect(data).toHaveLength(450);
  });
  it("propaga erro de um lote", async () => {
    const { error } = await fetchInChunks<string>(["a"], async () => ({
      data: null,
      error: new Error("x"),
    }));
    expect(error).toBeTruthy();
  });
});

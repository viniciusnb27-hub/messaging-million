import { describe, expect, it, vi } from "vitest";
import { isStaleChunkError, reloadForStaleChunk } from "@/lib/stale-chunk-reload";

function fakeWindow() {
  const store = new Map<string, string>();
  const reload = vi.fn();
  const win = {
    location: { reload } as unknown as Location,
    sessionStorage: {
      getItem: (k: string) => store.get(k) ?? null,
      setItem: (k: string, v: string) => void store.set(k, v),
    } as unknown as Storage,
  };
  return { win, reload };
}

describe("recarregar quando o deploy apaga o arquivo da versão anterior", () => {
  it("reconhece os erros de importação dos navegadores", () => {
    expect(
      isStaleChunkError(
        new TypeError(
          "Failed to fetch dynamically imported module: https://crm/assets/Empresa-abc.js",
        ),
      ),
    ).toBe(true);
    expect(isStaleChunkError(new TypeError("error loading dynamically imported module"))).toBe(
      true,
    );
    expect(isStaleChunkError(new TypeError("Importing a module script failed."))).toBe(true);
    expect(isStaleChunkError(new Error("Unable to preload CSS for /assets/x.css"))).toBe(true);
    expect(isStaleChunkError(Object.assign(new Error("x"), { name: "ChunkLoadError" }))).toBe(true);
  });

  it("não confunde com erro comum da tela", () => {
    expect(isStaleChunkError(new TypeError("Cannot read properties of undefined"))).toBe(false);
    expect(isStaleChunkError(null)).toBe(false);
  });

  it("recarrega uma vez e não entra em loop dentro de 30 s", () => {
    const { win, reload } = fakeWindow();
    expect(reloadForStaleChunk(win, 1_000_000)).toBe(true);
    expect(reloadForStaleChunk(win, 1_010_000)).toBe(false);
    expect(reload).toHaveBeenCalledTimes(1);
    expect(reloadForStaleChunk(win, 1_031_000)).toBe(true);
    expect(reload).toHaveBeenCalledTimes(2);
  });

  it("sem sessionStorage não recarrega", () => {
    const reload = vi.fn();
    const win = {
      location: { reload } as unknown as Location,
      get sessionStorage(): Storage {
        throw new Error("blocked");
      },
    };
    expect(reloadForStaleChunk(win, 1)).toBe(false);
    expect(reload).not.toHaveBeenCalled();
  });
});

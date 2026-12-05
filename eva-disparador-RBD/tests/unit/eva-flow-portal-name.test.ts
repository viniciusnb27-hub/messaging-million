import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { EXECUTIVE_PORTAL_NAME } from "@/lib/eva/c-level-spaces";
import { getEvaRoleLabel } from "@/components/eva/nav";

function files(dir: string, ext: RegExp): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return files(path, ext);
    return ext.test(name) ? [path] : [];
  });
}

// Comments and audit reasons sent to the server keep the internal name.
const isCommentOrReason = (line: string) =>
  /^\s*(\/\/|\*|\/\*)/.test(line) || /\breason\b|p_reason/.test(line);

describe("EVA Flow: nome do portal da diretoria", () => {
  it("mostra EVA Flow e Diretoria, não C-Level", () => {
    expect(EXECUTIVE_PORTAL_NAME).toBe("EVA Flow");
    expect(getEvaRoleLabel("c_level")).toBe("Diretoria");
  });

  it("não volta a escrever C-Level em texto de tela", () => {
    const offenders = files("src", /\.(ts|tsx)$/).flatMap((path) => {
      const lines = readFileSync(path, "utf8").split("\n");
      return lines.flatMap((line, index) => {
        // A reason string may sit on the line after `reason:`.
        const previous = lines[index - 1] ?? "";
        if (!/C-Level/.test(line) || isCommentOrReason(line)) return [];
        if (/\breason:\s*$/.test(previous)) return [];
        return [`${path}:${index + 1}`];
      });
    });
    expect(offenders).toEqual([]);
  });

  it("a documentação do app (docs/empresa e docs/manual) fala EVA Flow", () => {
    const docs = [...files("docs/empresa", /\.md$/), ...files("docs/manual", /\.md$/)];
    const offenders = docs.flatMap((path) =>
      readFileSync(path, "utf8")
        .split("\n")
        .flatMap((line, index) =>
          /C-Level/.test(line) && !line.includes("antes chamado de C-Level")
            ? [`${path}:${index + 1}`]
            : [],
        ),
    );
    expect(offenders).toEqual([]);
  });
});

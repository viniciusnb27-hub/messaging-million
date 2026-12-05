import { describe, expect, it } from "vitest";
import { getMobileBottomEvaNavItems, type EvaNavItem } from "@/components/eva/nav";
import { GraduationCap } from "lucide-react";

const item = (href: string): EvaNavItem => ({ title: href, href, icon: GraduationCap });

describe("Academy na barra fixa do celular", () => {
  it("dono C-level tem o Academy entre os 4 atalhos", () => {
    const hrefs = getMobileBottomEvaNavItems("c_level", true).map((entry) => entry.href);
    expect(hrefs).toHaveLength(4);
    expect(hrefs).toContain("/academy");
  });

  it("c_level e admin sem ser dono também têm o Academy na barra", () => {
    for (const role of ["c_level", "admin"] as const) {
      const hrefs = getMobileBottomEvaNavItems(role, false).map((entry) => entry.href);
      expect(hrefs).toContain("/academy");
    }
  });

  it("troca só o 4º atalho e mantém a ordem dos 3 primeiros", () => {
    const items = ["/a", "/b", "/c", "/d", "/e", "/academy"].map(item);
    expect(getMobileBottomEvaNavItems("seller", false, null, items).map((e) => e.href)).toEqual([
      "/a",
      "/b",
      "/c",
      "/academy",
    ]);
  });

  it("não mexe quando o Academy já está entre os 4 ou quando o papel não tem Academy", () => {
    const comAcademy = ["/a", "/academy", "/b", "/c", "/d"].map(item);
    expect(
      getMobileBottomEvaNavItems("seller", false, null, comAcademy).map((e) => e.href),
    ).toEqual(["/a", "/academy", "/b", "/c"]);
    const semAcademy = ["/a", "/b", "/c", "/d", "/e"].map(item);
    expect(
      getMobileBottomEvaNavItems("seller", false, null, semAcademy).map((e) => e.href),
    ).toEqual(["/a", "/b", "/c", "/d"]);
  });
});

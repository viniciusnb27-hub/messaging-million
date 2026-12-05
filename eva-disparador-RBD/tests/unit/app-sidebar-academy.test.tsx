import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { getDesktopEvaNavItems } from "@/components/eva/nav";

const plannedRoutesSource = readFileSync("src/lib/eva/v11/planned-routes.tsx", "utf8");
const academyPageSource = readFileSync("src/pages/v11/AcademyNativeV11Page.tsx", "utf8");

describe("Academy native navigation", () => {
  it("keeps Academy available only to eligible operational roles", () => {
    for (const role of ["seller", "supervisor", "sales_manager", "franchise_manager"] as const) {
      expect(getDesktopEvaNavItems(role)).toEqual(
        expect.arrayContaining([expect.objectContaining({ title: "Academy", href: "/academy" })]),
      );
    }
    expect(getDesktopEvaNavItems("client")).not.toEqual(
      expect.arrayContaining([expect.objectContaining({ title: "Academy", href: "/academy" })]),
    );
  });

  it("registers Academy in the native EVA route inventory", () => {
    expect(plannedRoutesSource).toContain('{ moduleKey: "academy", path: "/academy"');
    expect(plannedRoutesSource).toContain("<AcademyNativeV11Page />");
  });

  it("preserves the current Supabase session instead of an external handoff", () => {
    expect(academyPageSource).not.toContain("academy-sso-handoff");
    expect(academyPageSource).not.toContain("window.location.assign");
    expect(academyPageSource).toContain("academy.completeLesson.mutate");
  });
});

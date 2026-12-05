import { describe, expect, it } from "vitest";
import {
  getCurrentDomainHref,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";
import { LayoutDashboard } from "lucide-react";

const items: readonly DomainNavigationItem[] = [
  { label: "Pipeline", href: "/crm", icon: LayoutDashboard },
  { label: "Meu Dia", href: "/crm/meu-dia", icon: LayoutDashboard },
];

describe("DomainWorkspaceShell active route", () => {
  it("selects the exact root on the workspace home", () => {
    expect(getCurrentDomainHref(items, "/crm")).toBe("/crm");
  });

  it("selects only the most specific child on a nested route", () => {
    expect(getCurrentDomainHref(items, "/crm/meu-dia")).toBe("/crm/meu-dia");
    expect(getCurrentDomainHref(items, "/crm/meu-dia/pendencias")).toBe("/crm/meu-dia");
  });
});

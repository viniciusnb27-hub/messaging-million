import { describe, expect, it } from "vitest";
import { safeNextPath } from "@/pages/Login";

describe("safeNextPath", () => {
  it.each([
    ["", "/"],
    ["?next=/", "/"],
    ["?next=/franquia", "/franquia"],
    ["?next=/financeiro/dre", "/financeiro/dre"],
    ["?next=/rota%3Fx%3Dhttps%253A%252F%252Fevil.example", "/rota?x=https%3A%2F%2Fevil.example"],
  ])("keeps internal EVA path from %s", (search, expected) => {
    expect(safeNextPath(search)).toBe(expected);
  });

  it.each(["?next=/crm", "?next=/crm/", "?next=/dashboard", "?next=/dashboard/"])(
    "normalizes legacy hub path %s to the workspace chooser",
    (search) => {
      expect(safeNextPath(search)).toBe("/");
    },
  );

  it.each([
    "?next=https%3A%2F%2Fevil.example",
    "?next=//evil.example",
    "?next=ftp%3A%2F%2Fevil.example",
  ])("rejects external redirect %s", (search) => {
    expect(safeNextPath(search)).toBe("/");
  });
});

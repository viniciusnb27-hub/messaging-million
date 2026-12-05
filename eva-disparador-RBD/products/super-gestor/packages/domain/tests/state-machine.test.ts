import { describe, expect, it } from "vitest";
import { transitions } from "../src/state-machine.js";

describe("state machines", () => {
  it("aceita transição válida", () => {
    expect(() => transitions.assertCharge("PENDING", "PAID")).not.toThrow();
  });

  it("bloqueia ativação impossível", () => {
    expect(() => transitions.assertCharge("CREATED", "SETTLED")).toThrow();
  });
});

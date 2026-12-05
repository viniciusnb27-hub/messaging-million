import { describe, expect, it } from "vitest";
import {
  ficha360ItemTitle,
  ficha360KindLabel,
  ficha360StatusLabel,
} from "@/components/eva/Customer360TimelineTab";

describe("Customer360TimelineTab", () => {
  it("rotula os tipos da ficha 360 em português", () => {
    expect(ficha360KindLabel("installment")).toBe("Parcela");
    expect(ficha360KindLabel("conversation")).toBe("Conversa");
  });

  it("mantém o tipo desconhecido em vez de esconder", () => {
    expect(ficha360KindLabel("novo_tipo")).toBe("novo_tipo");
  });

  it("traduz estados e eventos conhecidos e mantém os desconhecidos", () => {
    expect(ficha360StatusLabel("pending")).toBe("Pendente");
    expect(ficha360StatusLabel("overdue")).toBe("Atrasada");
    expect(ficha360StatusLabel("novo_estado")).toBe("novo_estado");
    expect(ficha360StatusLabel(null)).toBe("");
    expect(ficha360ItemTitle({ kind: "event", title: "status.changed" })).toBe(
      "Status do cliente mudou",
    );
    expect(ficha360ItemTitle({ kind: "event", title: "outro.evento" })).toBe("outro.evento");
    expect(ficha360ItemTitle({ kind: "contract", title: "status.changed" })).toBe("status.changed");
  });
});

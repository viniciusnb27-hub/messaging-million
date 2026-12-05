import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it } from "vitest";
import { LeadCard } from "@/components/eva/vender/LeadCard";
import { TodayQueue } from "@/components/eva/vender/TodayQueue";
import type { LeadCardModel } from "@/lib/eva/vender/contract";

const card: LeadCardModel = {
  leadId: "11111111-1111-4111-8111-111111111111",
  contactName: "Anderson Ferreira da Silva",
  contactNumber: "11999492436",
  productCode: "MOBIMEDICAL",
  stageName: null,
  queue: "due",
  primaryAction: "collect",
  reason: "Parcela vencida",
  dueAt: "2026-01-01T12:00:00.000Z",
  conversationId: null,
  unread: 0,
};

afterEach(cleanup);

describe("LeadCard", () => {
  it("mostra telefone formatado, produto e prazo em linha própria", () => {
    render(
      <MemoryRouter>
        <LeadCard card={card} onOpen={() => undefined} now={new Date("2026-01-02T12:00:00Z")} />
      </MemoryRouter>,
    );
    expect(screen.getByText("(11) 99949-2436")).toBeInTheDocument();
    expect(screen.getByText("MobiMedical")).toBeInTheDocument();
    const due = screen.getByText(/Atrasada/);
    const name = screen.getByText("Anderson Ferreira da Silva");
    expect(name.parentElement).not.toContainElement(due);
  });

  it("o link do cartão tem nome acessível e a ação de cobrança é 'Ver cobrança'", () => {
    render(
      <MemoryRouter>
        <LeadCard card={card} onOpen={() => undefined} />
      </MemoryRouter>,
    );
    expect(
      screen.getByRole("link", { name: "Abrir atendimento de Anderson Ferreira da Silva" }),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Ver cobrança" })).toBeInTheDocument();
  });
});

describe("TodayQueue", () => {
  it("usa singular e plural em atrasadas", () => {
    const { rerender } = render(
      <MemoryRouter>
        <TodayQueue queue="due" cards={[card]} onOpen={() => undefined} />
      </MemoryRouter>,
    );
    expect(screen.getByText("1 atrasada")).toBeInTheDocument();
    rerender(
      <MemoryRouter>
        <TodayQueue
          queue="due"
          cards={[card, { ...card, leadId: "22222222-2222-4222-8222-222222222222" }]}
          onOpen={() => undefined}
        />
      </MemoryRouter>,
    );
    expect(screen.getByText("2 atrasadas")).toBeInTheDocument();
  });
});

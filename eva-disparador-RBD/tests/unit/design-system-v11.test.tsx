import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  CLIENT_STATUSES,
  CLIENT_STATUS_CLASS,
  CLIENT_STATUS_LABEL,
  ClientStatusBadge,
  ErrorDataState,
  Pagination,
  ResponsiveTable,
  pageRange,
} from "@/components/eva/ds";

afterEach(cleanup);

describe("status do cliente", () => {
  it("tem rótulo e classe de cor para os 8 status da função única", () => {
    expect(CLIENT_STATUSES).toEqual([
      "DEGUSTACAO",
      "CORTESIA",
      "PAGANTE",
      "DEPENDENTE",
      "INADIMPLENTE",
      "SUSPENSO",
      "CANCELADO",
      "OPORTUNIDADE",
    ]);
    for (const status of CLIENT_STATUSES) {
      expect(CLIENT_STATUS_LABEL[status]).toBeTruthy();
      expect(CLIENT_STATUS_CLASS[status]).toBe(`eva-status-${status.toLowerCase()}`);
    }
  });

  it("mostra o selo e cai em 'Sem status' para valor desconhecido", () => {
    render(
      <>
        <ClientStatusBadge status="INADIMPLENTE" />
        <ClientStatusBadge status="INVENTADO" />
        <ClientStatusBadge status={null} />
      </>,
    );
    expect(screen.getByText("Inadimplente")).toBeTruthy();
    expect(screen.getAllByText("Sem status")).toHaveLength(2);
  });
});

describe("paginação", () => {
  it("calcula o intervalo e limita a página", () => {
    expect(pageRange(1, 10, 47)).toEqual({ from: 1, to: 10, pages: 5 });
    expect(pageRange(5, 10, 47)).toEqual({ from: 41, to: 47, pages: 5 });
    expect(pageRange(99, 10, 47)).toEqual({ from: 41, to: 47, pages: 5 });
    expect(pageRange(1, 10, 0)).toEqual({ from: 0, to: 0, pages: 1 });
  });

  it("desliga anterior na primeira página e chama onPageChange", () => {
    const onPageChange = vi.fn();
    render(<Pagination page={1} pageSize={10} total={25} onPageChange={onPageChange} />);
    expect(
      (screen.getByRole("button", { name: "Página anterior" }) as HTMLButtonElement).disabled,
    ).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "Próxima página" }));
    expect(onPageChange).toHaveBeenCalledWith(2);
    expect(screen.getByText("1–10 de 25")).toBeTruthy();
  });
});

describe("tabela responsiva", () => {
  const columns = [
    { key: "nome", header: "Cliente", cell: (row: { nome: string; dono: string }) => row.nome },
    { key: "dono", header: "Dono", cell: (row: { nome: string; dono: string }) => row.dono },
  ];

  it("renderiza tabela e lista de cartões com as mesmas linhas", () => {
    render(
      <ResponsiveTable
        caption="Clientes"
        columns={columns}
        rows={[{ nome: "Ana", dono: "Eva interno" }]}
        getRowKey={(row) => row.nome}
      />,
    );
    // Tabela (md+) e cartão (celular) existem no DOM; o CSS escolhe qual aparece.
    expect(screen.getAllByText("Ana")).toHaveLength(2);
    expect(screen.getByRole("list", { name: "Clientes" })).toBeTruthy();
  });

  it("mostra o estado vazio em português quando não há linhas", () => {
    render(
      <ResponsiveTable caption="Clientes" columns={columns} rows={[]} getRowKey={() => "x"} />,
    );
    expect(screen.getByText("Nenhum registro para os filtros escolhidos.")).toBeTruthy();
  });
});

describe("estado de erro", () => {
  it("esconde mensagem técnica em inglês e mantém a que já está em português", () => {
    const { rerender } = render(
      <ErrorDataState compact message="eva_c_level_system_health_failed" />,
    );
    expect(screen.queryByText(/eva_c_level/)).toBeNull();
    expect(screen.getByRole("alert").textContent).toContain("Os dados desta tela não chegaram");
    rerender(<ErrorDataState compact message="Você não tem acesso a esta tela." />);
    expect(screen.getByRole("alert").textContent).toContain("Detalhe: Você não tem acesso");
  });
});

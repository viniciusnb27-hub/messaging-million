import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import userEvent from "@testing-library/user-event";
import { EvaLlmChatPanel } from "../../src/components/eva/EvaLlmChatPanel";

describe("EvaLlmChatPanel", () => {
  afterEach(() => cleanup());

  it("presents the EVA intelligence as temporarily unavailable", () => {
    render(<EvaLlmChatPanel />);
    expect(screen.getByText("Converse com a EVA")).toBeInTheDocument();
    expect(
      screen.getByText(/Você ainda pode usar as demais ferramentas da EVA/i),
    ).toBeInTheDocument();
    expect(screen.getByText("Assistente temporariamente indisponível")).toBeInTheDocument();
    expect(screen.getByText("Pausado")).toBeInTheDocument();
    expect(
      screen.queryByText(/Llama local|VPS privado|sem efeitos externos/i),
    ).not.toBeInTheDocument();
    expect(screen.getByLabelText("Mensagem para a inteligência da EVA")).toBeDisabled();
    expect(screen.getByRole("button", { name: "Enviar mensagem" })).toBeDisabled();
  });

  it("does not send without an explicit callback", () => {
    render(<EvaLlmChatPanel />);
    expect(screen.getByLabelText("Mensagem para a inteligência da EVA")).toBeDisabled();
  });

  it("sends a trimmed message through the isolated gateway seam", async () => {
    const user = userEvent.setup();
    const onSend = vi.fn().mockResolvedValue(undefined);
    render(<EvaLlmChatPanel onSend={onSend} />);

    const input = screen.getByLabelText("Mensagem para a inteligência da EVA");
    await user.type(input, "  status do canal privado  ");
    await user.click(screen.getByRole("button", { name: "Enviar mensagem" }));

    await waitFor(() => expect(onSend).toHaveBeenCalledWith("status do canal privado"));
    expect(input).toHaveValue("");
  });

  it("keeps the adapter busy until an asynchronous response settles", async () => {
    const user = userEvent.setup();
    let resolveSend!: () => void;
    const onSend = vi.fn(
      () =>
        new Promise<void>((resolve) => {
          resolveSend = resolve;
        }),
    );
    render(<EvaLlmChatPanel onSend={onSend} />);

    const input = screen.getByLabelText("Mensagem para a inteligência da EVA");
    await user.type(input, "ping");
    const send = screen.getByRole("button", { name: "Enviar mensagem" });
    await user.click(send);
    expect(send).toBeDisabled();
    expect(input).toBeDisabled();
    expect(document.querySelector("[aria-busy='true']")).toBeTruthy();

    resolveSend();
    await waitFor(() => expect(input).not.toBeDisabled());
    expect(send).toBeDisabled();
  });
});

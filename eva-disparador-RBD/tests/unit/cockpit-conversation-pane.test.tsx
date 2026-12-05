import { webcrypto } from "node:crypto";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ConversationPane } from "@/components/inbox/ConversationPane";
import type { Conversation } from "@/components/inbox/types";
import type { QuickReply } from "@/lib/eva/seller-tools-client";
import { createFakeSupabase } from "./helpers/cockpit-supabase-mock";

const mocks = vi.hoisted(() => ({ supabase: null as unknown }));
vi.mock("@/integrations/supabase/client", () => ({
  get supabase() {
    return mocks.supabase;
  },
}));
vi.mock("@/components/crm/ConversationSaleBar", () => ({ ConversationSaleBar: () => null }));

const CONVERSATION_ID = "44444444-4444-4444-8444-444444444444";
const baseConversation: Conversation = {
  id: CONVERSATION_ID,
  agent_id: "agent",
  device_id: null,
  contact_number: "5541999990000@s.whatsapp.net",
  contact_name: "Ana Souza",
  status: "transferred",
  agent_paused: true,
  last_message_at: "2026-11-09T12:00:00.000Z",
  agents: { name: "Eva" },
  devices: null,
};

const replies: QuickReply[] = [
  {
    id: "r1",
    teamId: null,
    title: "Olá",
    body: "Olá! Aqui é da equipe, posso ajudar?",
    active: true,
  },
  {
    id: "r2",
    teamId: null,
    title: "Preço",
    body: "O plano individual sai por R$ 39,90.",
    active: true,
  },
];

let fake: ReturnType<typeof createFakeSupabase>;

beforeEach(() => {
  vi.stubGlobal("crypto", webcrypto);
  sessionStorage.clear();
  fake = createFakeSupabase({
    messages: [
      {
        id: "m1",
        conversation_id: CONVERSATION_ID,
        role: "user",
        content: "Quero saber o preço",
        media_url: null,
        media_type: null,
        created_at: "2026-11-09T11:59:00.000Z",
      },
    ],
  });
  fake.rpc.mockImplementation(async (name: string) => ({
    data: name === "eva_conversation_human_send_allowed" ? true : null,
    error: null,
  }));
  mocks.supabase = fake;
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

function renderPane(props: Partial<React.ComponentProps<typeof ConversationPane>> = {}) {
  const onConversationChange = vi.fn();
  render(
    <ConversationPane
      conversation={baseConversation}
      onConversationChange={onConversationChange}
      {...props}
    />,
  );
  return { onConversationChange };
}

describe("ConversationPane: envio", () => {
  it("lista a mensagem do cliente e envia pela edge com chave de idempotência", async () => {
    renderPane();
    expect(await screen.findByText("Quero saber o preço")).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText("Mensagem para o contato"), {
      target: { value: "Oi, Ana!" },
    });
    fireEvent.click(screen.getByLabelText("Enviar mensagem"));

    await waitFor(() => expect(fake.functions.invoke).toHaveBeenCalledTimes(1));
    const [name, options] = fake.functions.invoke.mock.calls[0] as unknown as [
      string,
      { body: { conversation_id: string; text: string; idempotency_key: string } },
    ];
    expect(name).toBe("send-message");
    expect(options.body.conversation_id).toBe(CONVERSATION_ID);
    expect(options.body.text).toBe("Oi, Ana!");
    expect(options.body.idempotency_key).toMatch(/^[0-9a-f-]{36}$/);
    await waitFor(() => expect(screen.getByLabelText("Mensagem para o contato")).toHaveValue(""));
  });

  it("reenvia o mesmo texto com a mesma chave quando o envio fica sem confirmação", async () => {
    fake.functions.invoke.mockResolvedValue({ data: { outcome: "delivery_unknown" }, error: null });
    renderPane();
    await screen.findByText("Quero saber o preço");

    const field = screen.getByLabelText("Mensagem para o contato");
    fireEvent.change(field, { target: { value: "Segue a proposta" } });
    fireEvent.click(screen.getByLabelText("Enviar mensagem"));
    await waitFor(() => expect(fake.functions.invoke).toHaveBeenCalledTimes(1));
    // Sem confirmação: o texto continua no campo para reenviar.
    expect(field).toHaveValue("Segue a proposta");

    fireEvent.click(screen.getByLabelText("Enviar mensagem"));
    await waitFor(() => expect(fake.functions.invoke).toHaveBeenCalledTimes(2));
    const keys = fake.functions.invoke.mock.calls.map(
      (call) => (call[1] as { body: { idempotency_key: string } }).body.idempotency_key,
    );
    expect(keys[0]).toBe(keys[1]);
  });

  it("bloqueia texto novo enquanto existe envio pendente", async () => {
    fake.functions.invoke.mockResolvedValue({ data: { outcome: "delivery_unknown" }, error: null });
    renderPane();
    await screen.findByText("Quero saber o preço");

    const field = screen.getByLabelText("Mensagem para o contato");
    fireEvent.change(field, { target: { value: "Primeira" } });
    fireEvent.click(screen.getByLabelText("Enviar mensagem"));
    await waitFor(() => expect(fake.functions.invoke).toHaveBeenCalledTimes(1));

    fireEvent.change(field, { target: { value: "Outro texto" } });
    fireEvent.click(screen.getByLabelText("Enviar mensagem"));
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(fake.functions.invoke).toHaveBeenCalledTimes(1);
  });

  it("não deixa digitar quando o banco nega o envio humano", async () => {
    fake.rpc.mockImplementation(async (name: string) => ({
      data: name === "eva_conversation_human_send_allowed" ? false : null,
      error: null,
    }));
    renderPane({ checkSendPermission: true });
    expect(await screen.findByRole("alert")).toHaveTextContent("não tem permissão");
    expect(screen.queryByLabelText("Mensagem para o contato")).not.toBeInTheDocument();
  });
});

describe("ConversationPane: assumir e devolver", () => {
  it("assume a conversa pela RPC governada e avisa quem guarda a conversa", async () => {
    const { onConversationChange } = renderPane({
      conversation: { ...baseConversation, agent_paused: false },
    });
    await screen.findByText("Quero saber o preço");

    fireEvent.click(screen.getByRole("button", { name: /Pausar/ }));

    await waitFor(() => expect(onConversationChange).toHaveBeenCalled());
    expect(fake.rpc).toHaveBeenCalledWith(
      "eva_conversation_takeover",
      expect.objectContaining({ p_conversation_id: CONVERSATION_ID }),
    );
    expect(onConversationChange.mock.calls[0][0]).toMatchObject({ agent_paused: true });
  });

  it("pede o formulário (e não chama a RPC) quando o cockpit assume a devolução", async () => {
    const onRequestReturn = vi.fn();
    renderPane({ onRequestReturn });
    await screen.findByText("Quero saber o preço");

    fireEvent.click(screen.getByRole("button", { name: /Retomar/ }));

    expect(onRequestReturn).toHaveBeenCalledTimes(1);
    expect(fake.rpc).not.toHaveBeenCalledWith("eva_conversation_return_to_ai", expect.anything());
  });

  it("Inbox legado: devolve à IA depois das perguntas, com a evidência obrigatória", async () => {
    const answers = ["Fechou a venda", "vendido", "Acompanhar o PIX", ""];
    const prompt = vi.spyOn(window, "prompt").mockImplementation(() => answers.shift() ?? "");
    const { onConversationChange } = renderPane();
    await screen.findByText("Quero saber o preço");

    fireEvent.click(screen.getByRole("button", { name: /Retomar/ }));

    await waitFor(() => expect(onConversationChange).toHaveBeenCalled());
    expect(prompt).toHaveBeenCalledTimes(4);
    expect(fake.rpc).toHaveBeenCalledWith(
      "eva_conversation_return_to_ai",
      expect.objectContaining({
        p_conversation_id: CONVERSATION_ID,
        p_summary: "Fechou a venda",
        p_outcome_code: "vendido",
        p_next_action: "Acompanhar o PIX",
      }),
    );
  });

  it("Inbox legado: sem resumo, resultado e próxima ação a RPC não é chamada", async () => {
    vi.spyOn(window, "prompt").mockImplementation(() => "");
    renderPane();
    await screen.findByText("Quero saber o preço");

    fireEvent.click(screen.getByRole("button", { name: /Retomar/ }));
    await new Promise((resolve) => setTimeout(resolve, 20));

    expect(fake.rpc).not.toHaveBeenCalledWith("eva_conversation_return_to_ai", expect.anything());
  });
});

describe("ConversationPane: respostas rápidas", () => {
  it("abre a lista com / e INSERE o texto no campo, sem enviar", async () => {
    renderPane({ quickReplies: replies });
    await screen.findByText("Quero saber o preço");

    const field = screen.getByLabelText("Mensagem para o contato");
    fireEvent.change(field, { target: { value: "/pre" } });

    const option = await screen.findByRole("option", { name: /Preço/ });
    fireEvent.mouseDown(option);

    expect(field).toHaveValue("O plano individual sai por R$ 39,90.");
    expect(fake.functions.invoke).not.toHaveBeenCalled();
    expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
  });

  it("escolhe com o teclado (seta e Enter) sem enviar a mensagem", async () => {
    renderPane({ quickReplies: replies });
    await screen.findByText("Quero saber o preço");

    const field = screen.getByLabelText("Mensagem para o contato");
    fireEvent.change(field, { target: { value: "/" } });
    await screen.findByRole("listbox");
    fireEvent.keyDown(field, { key: "ArrowDown" });
    fireEvent.keyDown(field, { key: "Enter" });

    expect(field).toHaveValue("O plano individual sai por R$ 39,90.");
    expect(fake.functions.invoke).not.toHaveBeenCalled();
  });

  it("Esc fecha a lista e mantém o que foi digitado", async () => {
    renderPane({ quickReplies: replies });
    await screen.findByText("Quero saber o preço");

    const field = screen.getByLabelText("Mensagem para o contato");
    fireEvent.change(field, { target: { value: "/ol" } });
    await screen.findByRole("listbox");
    fireEvent.keyDown(field, { key: "Escape" });

    expect(screen.queryByRole("listbox")).not.toBeInTheDocument();
    expect(field).toHaveValue("/ol");
  });
});

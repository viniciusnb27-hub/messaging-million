import { useEffect, useRef, useState } from "react";
import { useParams } from "react-router-dom";
import { Bot, CheckCircle2, Loader2, Send } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva";
import { toast } from "sonner";
import { describeError } from "@/lib/eva/conversation-errors";

type Msg = { role: "user" | "assistant"; content: string };

export default function PublicSimulatorPage() {
  const { token } = useParams();
  const [agent, setAgent] = useState<any>(null);
  const [config, setConfig] = useState<any>(null);
  const [messages, setMessages] = useState<Msg[]>([]);
  const [input, setInput] = useState("");
  const [loading, setLoading] = useState(false);
  const [typing, setTyping] = useState(false);
  const [transferred, setTransferred] = useState(false);
  const [notFound, setNotFound] = useState(false);
  const messagesEndRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!token) return;
    const load = async () => {
      const { data, error } = await supabase.functions.invoke("public-simulator-agent", {
        body: { token },
      });
      if (error || !data?.agent) {
        setNotFound(true);
        return;
      }

      const ag = data.agent;
      const cfg = data.config;
      setAgent(ag);
      setConfig(cfg);

      const welcomeMsg =
        ag.type === "receptive"
          ? cfg?.welcome_message || "Olá! Como posso ajudar?"
          : cfg?.first_prospecting_message || "Olá!";
      const formatted = welcomeMsg
        .replace("{{nome_contato}}", "Visitante")
        .replace("{{nome_agente}}", cfg?.agent_persona_name || "Agente")
        .replace("{{empresa}}", cfg?.company_name || "Empresa");
      setMessages([{ role: "assistant", content: formatted }]);
    };
    load();
  }, [token]);

  useEffect(() => {
    messagesEndRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [messages]);

  const sendMessage = async () => {
    if (!input.trim() || loading || !agent) return;
    const userMsg: Msg = { role: "user", content: input };
    setMessages((prev) => [...prev, userMsg]);
    setInput("");
    setTyping(true);

    await new Promise((resolve) => setTimeout(resolve, 1000 + Math.random() * 2000));
    setTyping(false);
    setLoading(true);

    try {
      const { data, error } = await supabase.functions.invoke("public-simulator-chat", {
        body: {
          token,
          messages: [...messages, userMsg],
        },
      });

      if (error) {
        const msg = (data as any)?.error || error.message || "Erro desconhecido";
        toast.error(msg);
        setLoading(false);
        return;
      }
      if ((data as any)?.error) {
        toast.error((data as any).error);
        setLoading(false);
        return;
      }
      if (!data?.response) {
        toast.error("Resposta vazia do agente");
        setLoading(false);
        return;
      }
      setMessages((prev) => [...prev, { role: "assistant", content: data.response }]);

      if (config?.qualification_questions) {
        const qCount = (config.qualification_questions as any[]).length;
        const userCount = [...messages, userMsg].filter((m) => m.role === "user").length;
        if (qCount > 0 && userCount >= qCount) setTransferred(true);
      }
    } catch (e: any) {
      toast.error(describeError(e, "Erro ao processar"));
    }
    setLoading(false);
  };

  if (notFound) {
    return (
      <div className="flex min-h-screen items-center justify-center p-4">
        <GlassCard className="max-w-md p-6 text-center">
          <StatusBadge tone="danger">Link expirado</StatusBadge>
          <p className="mt-4 text-xl font-semibold text-foreground">Link expirado ou inválido</p>
          <p className="mt-2 text-sm leading-6 text-muted-foreground">
            Este simulador público não está mais disponível.
          </p>
        </GlassCard>
      </div>
    );
  }

  if (!agent) {
    return (
      <div className="flex min-h-screen items-center justify-center">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }

  return (
    <div className="min-h-screen p-4 sm:p-6 lg:p-8">
      <div className="mx-auto flex min-h-[calc(100vh-2rem)] max-w-6xl flex-col gap-4">
        <GlassCard className="flex items-center gap-3 px-4 py-3 sm:px-5">
          <div className="flex h-10 w-10 items-center justify-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
            <Bot className="h-5 w-5" />
          </div>
          <div className="min-w-0">
            <p className="truncate text-sm font-semibold text-foreground">
              {config?.agent_persona_name || agent.name}
            </p>
            <p className="truncate text-xs text-muted-foreground">{config?.company_name || ""}</p>
          </div>
          <div className="ml-auto">
            <StatusBadge tone={transferred ? "success" : "info"}>
              {transferred ? "Qualificado" : "Em atendimento"}
            </StatusBadge>
          </div>
        </GlassCard>

        {transferred ? (
          <GlassCard className="border-emerald-400/20 bg-emerald-500/10 px-4 py-3 text-sm text-emerald-100">
            <div className="flex items-center gap-2">
              <CheckCircle2 className="h-4 w-4" />
              Lead qualificado!
            </div>
          </GlassCard>
        ) : null}

        <GlassCard className="flex min-h-0 flex-1 flex-col overflow-hidden p-0">
          <div className="flex-1 space-y-3 overflow-y-auto p-4 sm:p-5">
            {messages.map((msg, index) => (
              <div
                key={index}
                className={`flex ${msg.role === "user" ? "justify-end" : "justify-start"}`}
              >
                <div
                  className={`max-w-[84%] rounded-[1.25rem] px-4 py-3 text-sm leading-6 ${
                    msg.role === "user"
                      ? "rounded-br-md border border-primary/25 bg-primary/15 text-foreground"
                      : "rounded-bl-md border border-white/10 bg-white/[0.04] text-foreground"
                  }`}
                >
                  <p className="whitespace-pre-wrap">{msg.content}</p>
                </div>
              </div>
            ))}
            {typing ? (
              <div className="flex justify-start">
                <div className="rounded-[1.25rem] border border-white/10 bg-white/[0.04] px-4 py-3 text-sm text-muted-foreground">
                  digitando...
                </div>
              </div>
            ) : null}
            <div ref={messagesEndRef} />
          </div>

          <div className="border-t border-white/10 p-3 sm:p-4">
            <div className="mx-auto flex max-w-2xl gap-2">
              <Input
                value={input}
                onChange={(e) => setInput(e.target.value)}
                onKeyDown={(e) => e.key === "Enter" && !e.shiftKey && sendMessage()}
                placeholder="Digite uma mensagem..."
                disabled={loading}
                className="bg-background/40"
              />
              <Button size="icon" onClick={sendMessage} disabled={loading || !input.trim()}>
                {loading ? (
                  <Loader2 className="h-4 w-4 animate-spin" />
                ) : (
                  <Send className="h-4 w-4" />
                )}
              </Button>
            </div>
            <p className="mt-2 text-center text-xs text-muted-foreground">
              Desenvolvido com AgentFlow
            </p>
          </div>
        </GlassCard>
      </div>
    </div>
  );
}

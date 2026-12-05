import { useState } from "react";
import { CircleCheck } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";

type Result = { agentId: string; model: string; configuredStatus: string; state: string };

/** Verificação da conexão com a IA, escondida num bloco recolhido da tela Agentes. */
export function AgentLlmCheck() {
  const [busy, setBusy] = useState(false);
  const [okText, setOkText] = useState<string | null>(null);

  const run = async () => {
    setBusy(true);
    setOkText(null);
    const { data, error } = await supabase.functions.invoke("eva-agent-llm-health", {
      body: {
        action: "validate_openai_agents",
        reason: "Validacao da Diretoria autorizada antes da liberacao do atendimento reativo.",
      },
    });
    setBusy(false);
    if (error || !Array.isArray(data?.results)) {
      toast.error("Verificação não concluída. Nenhuma mensagem foi enviada.");
      return;
    }
    const results = data.results as Result[];
    const valid = results.filter((r) => r.state === "valid").length;
    setOkText(`${valid} de ${results.length} agentes com a IA funcionando.`);
    toast.success("Verificação concluída, sem enviar mensagens.");
  };

  return (
    <details className="text-sm text-muted-foreground">
      <summary className="min-h-11 cursor-pointer py-3">Verificar a conexão da IA</summary>
      <div className="space-y-2 pb-2">
        <p>Confere se a IA dos agentes responde. Nenhuma mensagem é enviada a clientes.</p>
        <Button variant="outline" size="sm" disabled={busy} onClick={() => void run()}>
          <CircleCheck className="mr-2 h-4 w-4" />
          {busy ? "Verificando…" : "Verificar agora"}
        </Button>
        {okText ? <p aria-live="polite">{okText}</p> : null}
      </div>
    </details>
  );
}

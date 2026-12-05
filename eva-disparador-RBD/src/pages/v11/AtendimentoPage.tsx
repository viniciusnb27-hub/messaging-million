import { lazy, Suspense } from "react";
import * as TabsPrimitive from "@radix-ui/react-tabs";
import { useSearchParams } from "react-router-dom";
import { useUserRole } from "@/hooks/useUserRole";
import {
  atendimentoAbasVisiveis,
  resolverAtendimentoAba,
  type AtendimentoAba,
} from "@/lib/eva/atendimento-abas";
import InboxPage from "@/pages/InboxPage";

const LogsPage = lazy(() => import("@/pages/LogsPage"));
const TransfersPage = lazy(() => import("@/pages/TransfersPage"));

const ROTULOS: Record<AtendimentoAba, string> = {
  "ao-vivo": "Ao vivo",
  historico: "Histórico",
  transferencias: "Transferências",
};

/**
 * Atendimento: Inbox ao vivo, histórico das conversas (antes /logs) e transferências
 * (antes /transfers) numa tela só. Quem só tem "Ao vivo" vê o Inbox sem barra de abas.
 */
export default function AtendimentoPage() {
  const { role } = useUserRole();
  const [params, setParams] = useSearchParams();
  const visiveis = atendimentoAbasVisiveis(role);
  const aba = resolverAtendimentoAba(params.get("aba"), visiveis);

  if (visiveis.length === 1) return <InboxPage />;

  return (
    <TabsPrimitive.Root
      value={aba}
      onValueChange={(valor) => {
        const proximo = new URLSearchParams(params);
        if (valor === "ao-vivo") proximo.delete("aba");
        else proximo.set("aba", valor);
        setParams(proximo, { replace: true });
      }}
      className="min-w-0"
    >
      <TabsPrimitive.List
        aria-label="Atendimento"
        className="flex h-12 min-w-0 max-w-full items-center gap-2 overflow-x-auto border-b bg-background"
      >
        {visiveis.map((valor) => (
          <TabsPrimitive.Trigger
            key={valor}
            value={valor}
            className="inline-flex items-center rounded-full px-3 py-1.5 text-sm font-medium text-muted-foreground transition data-[state=active]:bg-primary/10 data-[state=active]:text-foreground"
          >
            {ROTULOS[valor]}
          </TabsPrimitive.Trigger>
        ))}
      </TabsPrimitive.List>
      <TabsPrimitive.Content value="ao-vivo" className="min-w-0 outline-none">
        <InboxPage embedded />
      </TabsPrimitive.Content>
      {visiveis.includes("historico") ? (
        <TabsPrimitive.Content
          value="historico"
          className="min-w-0 max-w-full overflow-x-auto pt-5 outline-none md:pt-7"
        >
          <Suspense fallback={null}>
            <LogsPage />
          </Suspense>
        </TabsPrimitive.Content>
      ) : null}
      <TabsPrimitive.Content
        value="transferencias"
        className="min-w-0 max-w-full overflow-x-auto pt-5 outline-none md:pt-7"
      >
        <Suspense fallback={null}>
          <TransfersPage />
        </Suspense>
      </TabsPrimitive.Content>
    </TabsPrimitive.Root>
  );
}

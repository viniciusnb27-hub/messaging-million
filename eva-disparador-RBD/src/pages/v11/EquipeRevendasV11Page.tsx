import * as TabsPrimitive from "@radix-ui/react-tabs";
import { useSearchParams } from "react-router-dom";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getEvaV11Module } from "@/lib/eva/v11/modules";
import { isEvaV11ModuleAllowed } from "@/lib/eva/v11/module-access";
import TeamManagementV11Page from "@/pages/v11/TeamManagementV11Page";
import RevendaManagementV11Page from "@/pages/v11/RevendaManagementV11Page";

type Aba = "equipe" | "revendas";

/**
 * Equipe e revendas numa tela só (as duas leem eva_team_management_summary). A aba Equipe segue o
 * acesso de /gestao/equipe (a rota que guarda esta página); a aba Revendas só aparece para quem
 * passaria na guarda do módulo management.revendas. /gestao/revendas redireciona para
 * /gestao/equipe?aba=revendas.
 */
export default function EquipeRevendasV11Page() {
  const runtime = useEvaV11Runtime();
  const [params, setParams] = useSearchParams();
  const podeVerRevendas = isEvaV11ModuleAllowed(
    getEvaV11Module("management.revendas"),
    runtime.data,
  );
  const aba: Aba = params.get("aba") === "revendas" && podeVerRevendas ? "revendas" : "equipe";

  if (!podeVerRevendas) return <TeamManagementV11Page />;

  return (
    <TabsPrimitive.Root
      value={aba}
      onValueChange={(valor) => {
        const proximo = new URLSearchParams(params);
        if (valor === "equipe") proximo.delete("aba");
        else proximo.set("aba", valor);
        setParams(proximo, { replace: true });
      }}
      className="space-y-6"
    >
      <TabsPrimitive.List
        aria-label="Equipe e revendas"
        className="eva-chip-surface inline-flex h-auto flex-wrap gap-2 rounded-[1.1rem] p-1.5"
      >
        {(["equipe", "revendas"] as const).map((valor) => (
          <TabsPrimitive.Trigger
            key={valor}
            value={valor}
            className="inline-flex items-center rounded-[0.9rem] px-3 py-2 text-sm font-medium text-muted-foreground transition data-[state=active]:bg-background/86 data-[state=active]:text-foreground"
          >
            {valor === "equipe" ? "Equipe" : "Revendas"}
          </TabsPrimitive.Trigger>
        ))}
      </TabsPrimitive.List>
      <TabsPrimitive.Content value="equipe" className="outline-none">
        <TeamManagementV11Page />
      </TabsPrimitive.Content>
      <TabsPrimitive.Content value="revendas" className="outline-none">
        <RevendaManagementV11Page />
      </TabsPrimitive.Content>
    </TabsPrimitive.Root>
  );
}

import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { supabase } from "@/integrations/supabase/client";
import { useMobiPedidosStores } from "@/lib/eva/mobipedidos-backoffice";
import { errorLabel, isForbiddenError, parseLogisticaStatus, providerHealth } from "./status";

function formatDate(value: string | null) {
  if (!value) return "—";
  return new Date(value).toLocaleString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
  });
}

async function fetchStatus(restaurantId: string) {
  // As RPCs do MobiPedidos ficam no esquema `pedidos`, fora do catálogo tipado do EVA.
  const client = supabase as unknown as {
    schema: (name: string) => {
      rpc: (
        fn: string,
        args: Record<string, unknown>,
      ) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;
    };
  };
  const { data, error } = await client
    .schema("pedidos")
    .rpc("mobipedidos_od_logistics_status", { p_restaurant_id: restaurantId });
  if (error) {
    throw Object.assign(new Error(error.message || "mobipedidos_logistica_status_failed"), {
      code: (error as { code?: string }).code,
    });
  }
  return parseLogisticaStatus(data);
}

function StorePicker({ onPick }: { onPick: (id: string) => void }) {
  const [search, setSearch] = useState("");
  const stores = useMobiPedidosStores({ search: search.trim() || null, limit: 8 });
  return (
    <section className="space-y-3">
      <div>
        <h2 className="text-base font-semibold">Escolha a loja</h2>
        <p className="mt-1 text-xs text-muted-foreground">
          Os entregadores parceiros são configurados loja a loja.
        </p>
      </div>
      <Input
        value={search}
        onChange={(event) => setSearch(event.target.value)}
        placeholder="Buscar loja pelo nome"
        aria-label="Buscar loja"
      />
      {stores.isLoading ? <LoadingState rows={2} label="Carregando lojas" /> : null}
      {stores.isError ? (
        <ErrorDataState
          compact
          title="Não foi possível carregar as lojas"
          onRetry={() => void stores.refetch()}
        />
      ) : null}
      {stores.data ? (
        <ul className="divide-y divide-border rounded-md border border-border">
          {stores.data.items.map((store) => (
            <li key={store.restaurant_id}>
              <button
                type="button"
                className="flex min-h-11 w-full items-center justify-between gap-3 px-3 py-2 text-left text-sm hover:bg-muted"
                onClick={() => onPick(store.restaurant_id)}
              >
                <span className="truncate font-medium">{store.name}</span>
                <span className="shrink-0 text-xs text-muted-foreground">{store.slug}</span>
              </button>
            </li>
          ))}
          {stores.data.items.length === 0 ? (
            <li className="p-2">
              <EmptyDataState
                title="Nenhuma loja encontrada"
                description="Confira o nome digitado e tente de novo."
              />
            </li>
          ) : null}
        </ul>
      ) : null}
    </section>
  );
}

/** Card "Entregadores parceiros": estado dos operadores Open Delivery Logistics por loja. Só leitura. */
export default function LogisticaProvidersPanel({
  restaurantId: fixedRestaurantId = null,
}: {
  restaurantId?: string | null;
}) {
  const [picked, setPicked] = useState<string | null>(null);
  const restaurantId = fixedRestaurantId ?? picked;
  const q = useQuery({
    queryKey: ["mobipedidos-logistica-status", restaurantId],
    enabled: Boolean(restaurantId),
    retry: false,
    staleTime: 30_000,
    queryFn: () => fetchStatus(restaurantId as string),
  });

  if (!restaurantId) return <StorePicker onPick={setPicked} />;
  if (q.isLoading) return <LoadingState rows={2} label="Carregando entregadores parceiros" />;
  if (q.isError && isForbiddenError(q.error)) {
    return (
      <Alert>
        <AlertTitle>Sem permissão para esta loja</AlertTitle>
        <AlertDescription>
          Só dono, administrador ou gerente da loja veem os entregadores parceiros.
        </AlertDescription>
      </Alert>
    );
  }
  if (q.isError || !q.data) {
    return (
      <ErrorDataState
        title="Não foi possível ler os entregadores parceiros"
        onRetry={() => void q.refetch()}
      />
    );
  }
  const s = q.data;
  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold">Entregadores parceiros</h2>
        <Button
          variant="outline"
          className="min-h-11"
          disabled={q.isFetching}
          onClick={() => void q.refetch()}
        >
          Atualizar
        </Button>
      </div>
      <div className="flex flex-wrap items-center gap-2 text-sm">
        <StatusBadge tone={s.integrationEnabled ? "success" : "neutral"}>
          {s.integrationEnabled ? "Integração ligada" : "Integração desligada"}
        </StatusBadge>
        <StatusBadge tone={s.moduleEnabled ? "success" : "neutral"}>
          {s.moduleEnabled ? "Entrega externa ligada" : "Entrega externa desligada"}
        </StatusBadge>
        <span className="text-muted-foreground">
          Provedor da loja: {s.providers.find((p) => p.selected)?.label ?? "nenhum"}
          {s.selectedProvider && !s.profileEnabled ? " (perfil da loja desligado)" : ""}
        </span>
      </div>
      <div className="grid gap-3 md:grid-cols-2">
        {s.providers.map((p) => {
          const h = providerHealth(p);
          return (
            <GlassCard key={p.provider} className="space-y-1 p-4 text-sm">
              <div className="flex items-center justify-between gap-2">
                <strong>
                  {p.label}
                  {p.selected ? " · em uso" : ""}
                </strong>
                <StatusBadge tone={h.tone}>{h.label}</StatusBadge>
              </div>
              <div className="text-muted-foreground">
                Credencial: {p.hasCredentials ? (p.clientIdMasked ?? "gravada") : "não cadastrada"}
              </div>
              <div className="text-muted-foreground">
                Último sucesso: {formatDate(p.lastSuccessAt)}
              </div>
              <div className="text-muted-foreground">
                Último erro: {formatDate(p.lastErrorAt)}
                {errorLabel(p.lastErrorCode) ? ` (${errorLabel(p.lastErrorCode)})` : ""}
                {p.consecutiveFailures > 0 ? ` · ${p.consecutiveFailures} falha(s) seguida(s)` : ""}
              </div>
            </GlassCard>
          );
        })}
      </div>
    </div>
  );
}

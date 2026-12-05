import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  fetchGoogleOverview,
  finishGoogleConnection,
  googleActionMessage,
  fetchGoogleStores,
  GOOGLE_STATUS_LABEL,
} from "@/lib/eva/mobipedidos-google-business";
import { Line } from "../../IntegrationSettingsPanels";
import { GoogleBusinessReviews } from "./GoogleBusinessReviews";
import { GoogleBusinessSettings } from "./GoogleBusinessSettings";

/**
 * Painel do Google Business no MobiPedidos (portal C-Level, /admin/integracoes): escolhe a loja,
 * conecta o perfil do Google, define o que sincronizar (horário, feriado, telefone, links) e lê e
 * responde as avaliações. Nasce desligado: sem a flag mobipedidos.google_business nada é enviado ao Google.
 */
export function GoogleBusinessPanel() {
  const stores = useQuery({
    queryKey: ["eva-google-business", "stores"],
    queryFn: fetchGoogleStores,
  });
  const [selected, setSelected] = useState("");
  const client = useQueryClient();
  // Retorno do Google: code e state chegam na URL; o portal os entrega à Edge com o JWT do usuário logado.
  useEffect(() => {
    const url = new URL(window.location.href);
    const code = url.searchParams.get("code");
    const state = url.searchParams.get("state");
    if (!code || !state || !/^[0-9a-f]{64}$/.test(state)) return;
    url.searchParams.delete("code");
    url.searchParams.delete("state");
    url.searchParams.delete("scope");
    window.history.replaceState({}, "", url.toString());
    finishGoogleConnection(code, state)
      .then((result) => {
        toast.success(
          result.location_found
            ? "Google conectado."
            : "Google conectado. Informe o local do Google desta loja.",
        );
        return client.invalidateQueries({ queryKey: ["eva-google-business"] });
      })
      .catch((error) => toast.error(googleActionMessage(error)));
  }, [client]);
  useEffect(() => {
    if (!selected && stores.data?.stores[0]) setSelected(stores.data.stores[0].restaurant_id);
  }, [selected, stores.data]);

  const overview = useQuery({
    queryKey: ["eva-google-business", "overview", selected],
    queryFn: () => fetchGoogleOverview(selected),
    enabled: Boolean(selected),
  });

  if (stores.isLoading) return <LoadingState rows={1} label="Carregando lojas" />;
  if (stores.isError || !stores.data) {
    return <ErrorDataState compact onRetry={() => void stores.refetch()} />;
  }
  const { flag_enabled: flagEnabled, stores: rows } = stores.data;
  const current = rows.find((row) => row.restaurant_id === selected);

  return (
    <div className="space-y-4" data-testid="google-business-panel">
      <GlassCard className="min-w-0 space-y-3 p-5">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <h2 className="text-base font-semibold">Google Business · venda direta</h2>
          <StatusBadge tone={flagEnabled ? "success" : "neutral"}>
            {flagEnabled ? "Ligado" : "Desligado"}
          </StatusBadge>
        </div>
        <p className="text-sm text-muted-foreground">
          Botão “Pedir online” no perfil da loja no Google e no Maps, apontando para o cardápio do
          MobiPedidos, sem comissão do Google. O botão depende da aprovação do Google ao parceiro.
        </p>
        {rows.length === 0 ? (
          <EmptyDataState
            title="Nenhuma loja ainda"
            description="Quando houver loja ativa no MobiPedidos, ela aparece aqui para conectar ao Google."
          />
        ) : (
          <div className="space-y-1">
            <Label htmlFor="google-store">Loja</Label>
            <Select value={selected} onValueChange={setSelected}>
              <SelectTrigger id="google-store" className="min-h-11 w-full">
                <SelectValue placeholder="Escolha a loja" />
              </SelectTrigger>
              <SelectContent>
                {rows.map((row) => (
                  <SelectItem key={row.restaurant_id} value={row.restaurant_id}>
                    {row.name} — {GOOGLE_STATUS_LABEL[row.status]}
                    {row.unanswered_reviews > 0 ? ` (${row.unanswered_reviews} sem resposta)` : ""}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        )}
        {current ? (
          <Line label="Avaliações sem resposta" value={String(current.unanswered_reviews)} />
        ) : null}
      </GlassCard>
      {overview.data && selected ? (
        <>
          <GoogleBusinessSettings key={selected} restaurantId={selected} overview={overview.data} />
          <GoogleBusinessReviews restaurantId={selected} />
        </>
      ) : null}
      {overview.isError ? <ErrorDataState compact onRetry={() => void overview.refetch()} /> : null}
    </div>
  );
}

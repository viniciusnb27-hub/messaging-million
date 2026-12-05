import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ChevronDown, ChevronUp, Copy, UserX } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { formatUnroutedReason, type UnroutedInboundRow } from "@/lib/eva/unrouted-inbound";

type QueryResult = { data: unknown; error: { message?: string } | null };
type UntypedTable = {
  select: (columns: string) => {
    eq: (
      column: string,
      value: string,
    ) => {
      order: (
        column: string,
        options: { ascending: boolean },
      ) => { limit: (count: number) => PromiseLike<QueryResult> };
    };
  };
};
type UntypedClient = {
  from: (table: string) => UntypedTable;
};
const db = supabase as unknown as UntypedClient;

const QUERY_KEY = ["eva", "inbox", "unrouted-inbound"] as const;

/**
 * "Sem atendente": WhatsApp messages that reached a chip without any agent to
 * answer them. A person sees them here instead of losing them; the fix for the
 * chip is in Integrações → Atendimento pelo WhatsApp.
 */
export function UnroutedInboundPanel({
  devices,
}: {
  devices: ReadonlyArray<{ id: string; name: string }>;
}) {
  const [open, setOpen] = useState(false);
  const queryClient = useQueryClient();
  const rows = useQuery({
    queryKey: QUERY_KEY,
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await db
        .from("inbound_routing_conflicts")
        .select(
          "id, device_id, contact_number, contact_name, content, media_type, reason, created_at",
        )
        .eq("status", "unresolved")
        .order("created_at", { ascending: false })
        .limit(50);
      if (error) throw new Error(error.message || "unrouted_inbound_read_failed");
      return (data ?? []) as UnroutedInboundRow[];
    },
  });
  const resolve = useMutation({
    mutationFn: async (input: { id: string; status: "resolved" | "discarded" }) => {
      const { error } = await evaRpc("eva_inbound_unrouted_resolve", {
        p_id: input.id,
        p_status: input.status,
      });
      if (error) throw new Error(error.message || "unrouted_inbound_resolve_failed");
    },
    onError: () => toast.error("Não foi possível atualizar a mensagem."),
    onSettled: () => queryClient.invalidateQueries({ queryKey: QUERY_KEY }),
  });

  const items = rows.data ?? [];
  if (items.length === 0) return null;
  const deviceName = (id: string) => devices.find((device) => device.id === id)?.name ?? "chip";

  return (
    <section
      className="rounded-md border border-warning/40 bg-warning/10"
      aria-label="Mensagens sem atendente"
    >
      <button
        type="button"
        className="flex w-full items-center justify-between gap-2 px-3 py-2 text-left text-xs font-medium focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        onClick={() => setOpen((value) => !value)}
        aria-expanded={open}
      >
        <span className="flex items-center gap-2">
          <UserX className="h-4 w-4" aria-hidden="true" />
          Sem atendente ({items.length})
        </span>
        {open ? <ChevronUp className="h-4 w-4" /> : <ChevronDown className="h-4 w-4" />}
      </button>
      {open ? (
        <ul className="max-h-72 divide-y divide-warning/20 overflow-y-auto border-t border-warning/30">
          {items.map((item) => (
            <li key={item.id} className="space-y-1 px-3 py-2 text-xs">
              <div className="flex flex-wrap items-center justify-between gap-1">
                <strong>{item.contact_name || item.contact_number}</strong>
                <span className="text-muted-foreground">
                  {deviceName(item.device_id)} ·{" "}
                  {new Date(item.created_at).toLocaleString("pt-BR", {
                    timeZone: "America/Sao_Paulo",
                    day: "2-digit",
                    month: "2-digit",
                    hour: "2-digit",
                    minute: "2-digit",
                  })}
                </span>
              </div>
              <p className="line-clamp-3 text-foreground">
                {item.content || (item.media_type ? `[${item.media_type}]` : "[sem texto]")}
              </p>
              <p className="text-muted-foreground">{formatUnroutedReason(item.reason)}</p>
              <div className="flex flex-wrap gap-1 pt-1">
                <Button
                  size="sm"
                  variant="outline"
                  className="h-7 px-2 text-xs"
                  onClick={() => {
                    void navigator.clipboard
                      ?.writeText(item.contact_number)
                      .then(() => toast.success("Número copiado."));
                  }}
                >
                  <Copy className="h-3 w-3" /> Copiar número
                </Button>
                <Button
                  size="sm"
                  className="h-7 px-2 text-xs"
                  disabled={resolve.isPending}
                  onClick={() => resolve.mutate({ id: item.id, status: "resolved" })}
                >
                  Atendida
                </Button>
                <Button
                  size="sm"
                  variant="ghost"
                  className="h-7 px-2 text-xs"
                  disabled={resolve.isPending}
                  onClick={() => resolve.mutate({ id: item.id, status: "discarded" })}
                >
                  Descartar
                </Button>
              </div>
            </li>
          ))}
        </ul>
      ) : null}
    </section>
  );
}

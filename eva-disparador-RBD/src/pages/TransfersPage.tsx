import { useEffect, useMemo, useState } from "react";
import { useNavigate } from "react-router-dom";
import { ExternalLink, RefreshCw, Search, UserCheck } from "lucide-react";
import { format } from "date-fns";
import { ptBR } from "date-fns/locale";
import { supabase } from "@/integrations/supabase/client";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { GlassCard, PageHeader, ResponsiveDataView, StatusBadge } from "@/components/eva";

type TransferredLead = {
  id: string;
  contact_number: string;
  contact_name: string | null;
  last_message_at: string | null;
  created_at: string;
  agent_id: string;
  device_id: string | null;
  agents: { name: string; transfer_number: string | null } | null;
  devices: { name: string } | null;
  message_count: number;
};

export default function TransfersPage() {
  const user = useAuthStore((s) => s.user);
  const navigate = useNavigate();
  const [leads, setLeads] = useState<TransferredLead[]>([]);
  const [agents, setAgents] = useState<{ id: string; name: string }[]>([]);
  const [loading, setLoading] = useState(true);
  const [search, setSearch] = useState("");
  const [agentFilter, setAgentFilter] = useState("all");

  const fetchData = async () => {
    if (!user) return;
    setLoading(true);

    const { data: agentList } = await supabase
      .from("agents")
      .select("id, name")
      .eq("user_id", user.id);
    setAgents(agentList ?? []);

    const { data: convs } = await supabase
      .from("conversations")
      .select(
        "id, contact_number, contact_name, last_message_at, created_at, agent_id, device_id, agents(name, transfer_number), devices(name), messages(count)",
      )
      .eq("status", "transferred")
      // Only the selected company: the owner can read every company's conversations.
      .filter(
        "empresa_id",
        "eq",
        getSelectedEmpresaId(user.id) ?? "00000000-0000-0000-0000-000000000000",
      )
      .order("last_message_at", { ascending: false })
      .limit(500);

    if (convs) {
      // One request: the database counts the messages of each conversation,
      // instead of ten sequential reads of message rows cut off at 1,000 rows.
      setLeads(
        (convs as any[]).map(({ messages, ...c }) => ({
          ...c,
          message_count: messages?.[0]?.count ?? 0,
        })) as TransferredLead[],
      );
    }

    setLoading(false);
  };

  useEffect(() => {
    fetchData();
  }, [user]);

  const filtered = leads.filter((l) => {
    const matchSearch = (l.contact_name || l.contact_number || "")
      .toLowerCase()
      .includes(search.toLowerCase());
    const matchAgent = agentFilter === "all" || l.agent_id === agentFilter;
    return matchSearch && matchAgent;
  });

  const formatDate = (d: string | null) => {
    if (!d) return "—";
    return format(new Date(d), "dd/MM/yy HH:mm", { locale: ptBR });
  };

  const table = (
    <div className="min-w-0 overflow-x-auto">
      <table className="min-w-[980px] w-full">
        <thead>
          <tr className="border-b border-border text-left text-xs uppercase tracking-[0.2em] text-muted-foreground">
            <th className="py-3 pr-4 font-medium">Contato</th>
            <th className="py-3 pr-4 font-medium">Agente</th>
            <th className="py-3 pr-4 font-medium">Dispositivo</th>
            <th className="py-3 pr-4 font-medium">Transferido p/</th>
            <th className="py-3 pr-4 font-medium text-center">Msgs</th>
            <th className="py-3 pr-4 font-medium">Data</th>
            <th className="py-3 pr-4 font-medium" />
          </tr>
        </thead>
        <tbody>
          {filtered.map((lead) => (
            <tr
              key={lead.id}
              className="cursor-pointer border-b border-border last:border-b-0 hover:bg-foreground/[0.03]"
              onClick={() => navigate(`/inbox/${lead.id}`)}
            >
              <td className="py-4 pr-4">
                <p className="text-sm font-medium text-foreground">
                  {lead.contact_name || lead.contact_number}
                </p>
                {lead.contact_name ? (
                  <p className="mt-1 text-xs text-muted-foreground">{lead.contact_number}</p>
                ) : null}
              </td>
              <td className="py-4 pr-4">
                <Badge variant="outline" className="border-border bg-foreground/[0.03] text-xs">
                  {lead.agents?.name || "—"}
                </Badge>
              </td>
              <td className="py-4 pr-4 text-sm text-muted-foreground">
                {lead.devices?.name || "—"}
              </td>
              <td className="py-4 pr-4 text-sm text-foreground">
                {lead.agents?.transfer_number || "—"}
              </td>
              <td className="py-4 pr-4 text-center">
                <StatusBadge tone="info">{lead.message_count}</StatusBadge>
              </td>
              <td className="py-4 pr-4 text-sm text-muted-foreground">
                {formatDate(lead.last_message_at)}
              </td>
              <td className="py-4 pr-4 text-right">
                <ExternalLink className="h-4 w-4 text-muted-foreground" />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );

  const cards = (
    <div className="grid gap-3">
      {filtered.map((lead) => (
        <GlassCard
          key={lead.id}
          className="p-4 transition-transform duration-200 hover:-translate-y-0.5"
          as="article"
        >
          <button
            type="button"
            className="block w-full text-left"
            onClick={() => navigate(`/inbox/${lead.id}`)}
          >
            <div className="flex items-start justify-between gap-3">
              <div>
                <p className="text-sm font-semibold text-foreground">
                  {lead.contact_name || lead.contact_number}
                </p>
                <p className="mt-1 text-xs text-muted-foreground">
                  {lead.contact_name ? lead.contact_number : "Contato transferido"}
                </p>
              </div>
              <StatusBadge tone="info">{lead.message_count} msgs</StatusBadge>
            </div>
            <div className="mt-4 grid gap-2 sm:grid-cols-2">
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">
                  Agente
                </p>
                <p className="mt-1 text-sm text-foreground">{lead.agents?.name || "—"}</p>
              </div>
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">
                  Dispositivo
                </p>
                <p className="mt-1 text-sm text-foreground">{lead.devices?.name || "—"}</p>
              </div>
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">
                  Transferido p/
                </p>
                <p className="mt-1 text-sm text-foreground">
                  {lead.agents?.transfer_number || "—"}
                </p>
              </div>
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">Data</p>
                <p className="mt-1 text-sm text-foreground">{formatDate(lead.last_message_at)}</p>
              </div>
            </div>
          </button>
        </GlassCard>
      ))}
    </div>
  );

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Transfers"
        title="Leads transferidos"
        description="Leads que saíram do fluxo e agora podem ser retomados no inbox."
        meta={[
          { label: "Resultados", value: String(filtered.length), tone: "info" },
          { label: "Base", value: String(leads.length), tone: "neutral" },
        ]}
        actions={
          <Button variant="outline" size="sm" onClick={fetchData} disabled={loading}>
            <RefreshCw className={`mr-2 h-4 w-4 ${loading ? "animate-spin" : ""}`} />
            Atualizar
          </Button>
        }
      />

      <GlassCard className="p-4 sm:p-5">
        <div className="grid gap-3 lg:grid-cols-[minmax(0,1fr)_14rem]">
          <div className="relative">
            <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              placeholder="Buscar por nome ou número..."
              aria-label="Buscar por nome ou número"
              className="pl-9"
            />
          </div>
          <Select value={agentFilter} onValueChange={setAgentFilter}>
            <SelectTrigger>
              <SelectValue placeholder="Todos os agentes" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">Todos os agentes</SelectItem>
              {agents.map((agent) => (
                <SelectItem key={agent.id} value={agent.id}>
                  {agent.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      </GlassCard>

      <ResponsiveDataView
        title="Fila de retomada"
        description="No desktop a tabela preserva a leitura completa. No mobile, os cartões destacam o agente e o destino da transferência."
        table={<GlassCard className="p-4">{table}</GlassCard>}
        cards={cards}
        empty={
          <GlassCard className="p-6 sm:p-8">
            <div className="mx-auto flex max-w-lg flex-col items-center text-center">
              <div className="grid size-14 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
                <UserCheck className="h-6 w-6" />
              </div>
              <h3 className="mt-4 text-xl font-semibold text-foreground">
                Nenhum lead transferido
              </h3>
              <p className="mt-2 text-sm leading-6 text-muted-foreground">
                Quando a conversa mudar de mão, ela vai aparecer aqui para retomada rápida.
              </p>
            </div>
          </GlassCard>
        }
      />
    </div>
  );
}

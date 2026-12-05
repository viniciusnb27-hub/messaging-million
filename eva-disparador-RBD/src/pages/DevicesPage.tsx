import { useCallback, useEffect, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { useAuthStore } from "@/stores/authStore";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import {
  Smartphone,
  Plus,
  Wifi,
  WifiOff,
  QrCode,
  Trash2,
  RefreshCw,
  Bot,
  Search,
  Activity,
  ShieldCheck,
  ShieldAlert,
  Layers,
} from "lucide-react";
import { toast } from "sonner";
import { EmptyState, ErrorState, PageHeader } from "@/components/eva";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { deviceEmpresaQuery } from "@/lib/device-empresa-query";
import { ChipQrReconnectDialog } from "@/components/eva/ChipQrReconnectDialog";
import { needsReconnect, reconnectDeviceFromSearch } from "@/lib/eva/chip-qr-reconnect";
import { describeError } from "@/lib/eva/conversation-errors";
import { ChipCard } from "@/components/eva/ChipCard";
import { ChipActionDialog, type ChipActionRequest } from "@/components/eva/ChipActionDialog";
import { ChipPoolCard } from "@/components/eva/ChipPoolCard";
import { ChipRouterCard } from "@/components/eva/ChipRouterCard";
import { CustomerTypeAgentsCard } from "@/components/eva/CustomerTypeAgentsCard";
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from "@/components/ui/collapsible";
import { fetchChipPoolOverview, type ChipPoolOverview } from "@/lib/eva/chip-pool-client";
import { fetchWarmupOverview, type WarmupOverview } from "@/lib/eva/warmup-client";
import {
  AUTO_WARMUP_HREF,
  SALVY_HREF,
  autoWarmupBadge,
  buildChipViews,
  countChips,
  type ChipAction,
} from "@/lib/eva/chips-unified";
import { runChipAction } from "@/lib/eva/chips-actions";
import { TelasJuntadas } from "@/components/eva/TelasJuntadas";
import { ChipBatchAddDialog } from "@/components/eva/ChipBatchAddDialog";
import { ChipBatchBar } from "@/components/eva/ChipBatchBar";
import { ChipQrQueue } from "@/components/eva/ChipQrQueue";

type Device = {
  id: string;
  name: string;
  provider: "evolution" | "uazapi";
  instance_name: string;
  phone_number: string | null;
  status: string;
  qr_code: string | null;
  pair_code: string | null;
  last_connected_at: string | null;
  provider_state?: string | null;
  failure_streak?: number;
  last_health_check_at?: string | null;
  last_error_code?: string | null;
  circuit_open_until?: string | null;
  created_at: string;
  product_key?: string | null;
};

const productLabels: Record<string, string> = {
  MOBIMEDICAL: "MobiMedical",
  FREEMOBI: "FreeMobi",
  PRECIFICAKM: "PrecificaKM",
  ERP_CLINIC: "ERP e Clínica",
};

type DeviceDiagnostic = {
  provider: string;
  version: string | null;
  state: string;
  category: string;
  can_send: boolean;
  provider_status: string | null;
  message: string;
  latency_ms: number;
  checked_at: string;
};

const statusConfig: Record<string, { color: string; label: string }> = {
  connected: { color: "bg-success/20 text-success", label: "Conectado" },
  connecting: { color: "bg-warning/20 text-warning", label: "Conectando" },
  disconnected: { color: "bg-destructive/20 text-destructive", label: "Desconectado" },
  error: { color: "bg-muted text-muted-foreground", label: "Erro" },
};

const diagnosticCategoryLabels: Record<string, string> = {
  ok: "Saudável",
  pending: "Conectando",
  validation: "Configuração ou dados inválidos",
  auth: "Credencial inválida",
  licensing: "Licenciamento",
  disconnected: "Chip desconectado",
  rate_limit: "Limite do fornecedor",
  timeout: "Tempo esgotado",
  unavailable: "Fornecedor indisponível",
  duplicate: "Chip duplicado",
  unknown: "Falha não classificada",
};

export default function DevicesPage() {
  const user = useAuthStore((s) => s.user);
  const [devices, setDevices] = useState<Device[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [addOpen, setAddOpen] = useState(false);
  const [manageDevice, setManageDevice] = useState<Device | null>(null);
  const [deleteDevice, setDeleteDevice] = useState<Device | null>(null);
  const [linkedAgents, setLinkedAgents] = useState<any[]>([]);
  const [form, setForm] = useState({
    provider: "evolution" as "evolution" | "uazapi",
    name: "",
    api_url: "",
    credential: "",
    instance_name: "",
  });
  const [saving, setSaving] = useState(false);
  const [connecting, setConnecting] = useState(false);
  const [webhookInfo, setWebhookInfo] = useState<{
    current_url: string | null;
    expected_url: string;
    is_correct: boolean;
  } | null>(null);
  const [checkingWebhook, setCheckingWebhook] = useState(false);
  const [checkingDiagnostics, setCheckingDiagnostics] = useState(false);
  const [diagnostic, setDiagnostic] = useState<DeviceDiagnostic | null>(null);
  const [connectionMethod, setConnectionMethod] = useState<"qr" | "pair">("qr");
  const [phoneHint, setPhoneHint] = useState("");
  type ProviderInstance = {
    name: string;
    token: string | null;
    status: string;
    profileName: string | null;
  };
  const [providerInstances, setProviderInstances] = useState<{
    url: string;
    instances: ProviderInstance[];
  } | null>(null);
  const [loadingInstances, setLoadingInstances] = useState(false);
  const [instancesError, setInstancesError] = useState<string | null>(null);
  const [addMode, setAddMode] = useState<"create" | "existing">("create");
  const [createForm, setCreateForm] = useState({
    provider: "evolution" as "evolution" | "uazapi",
    name: "",
  });
  const [creating, setCreating] = useState(false);
  const [deviceProducts, setDeviceProducts] = useState<Record<string, string | null>>({});
  const [savingProduct, setSavingProduct] = useState(false);
  const [qrDevice, setQrDevice] = useState<Device | null>(null);
  const [warmup, setWarmup] = useState<WarmupOverview | null>(null);
  const [pool, setPool] = useState<ChipPoolOverview | null>(null);
  const [pending, setPending] = useState<ChipActionRequest>(null);
  const [acting, setActing] = useState(false);
  const [batchOpen, setBatchOpen] = useState(false);
  const [queueIds, setQueueIds] = useState<string[] | null>(null);
  const [searchParams, setSearchParams] = useSearchParams();

  const patchDevice = useCallback((deviceId: string, patch: Partial<Device>) => {
    setDevices((prev) => prev.map((d) => (d.id === deviceId ? { ...d, ...patch } : d)));
  }, []);

  const loadProviderInstances = async (provider: "evolution" | "uazapi") => {
    setLoadingInstances(true);
    setProviderInstances(null);
    setInstancesError(null);
    try {
      const fnName = provider === "uazapi" ? "uazapi-list-instances" : "evolution-list-instances";
      const { data, error } = await supabase.functions.invoke(fnName, { body: {} });
      if (error) throw error;
      setProviderInstances(data as { url: string; instances: ProviderInstance[] });
    } catch (e: any) {
      const msg = describeError(e, "Não foi possível listar as instâncias agora. Tente de novo.");
      setInstancesError(msg);
      toast.error(msg);
    } finally {
      setLoadingInstances(false);
    }
  };

  useEffect(() => {
    if (addOpen && addMode === "existing") loadProviderInstances(form.provider);
  }, [addOpen, addMode, form.provider]);

  const fetchDevices = async (quiet = false) => {
    if (!quiet) setLoading(true);
    const { data, error } = await supabase
      .from("devices")
      .select(
        "id, name, provider, instance_name, phone_number, status, qr_code, pair_code, last_connected_at, provider_state, failure_streak, last_health_check_at, last_error_code, circuit_open_until, created_at",
      )
      .order("created_at", { ascending: false });

    if (error) {
      console.error("devices_load_failed", { code: error.code });
      if (quiet) return;
      setDevices([]);
      setLoadError("Não foi possível carregar os chips agora.");
      setLoading(false);
      return;
    }

    const nextDevices = (data as Device[]) ?? [];
    setDevices(nextDevices);
    const empresaId = user ? getSelectedEmpresaId(user.id) : null;
    if (empresaId && nextDevices.length) {
      const { data: assignments } = await deviceEmpresaQuery
        .from("device_empresa_assignments")
        .select("device_id, product_key")
        .eq("empresa_id", empresaId)
        .is("released_at", null)
        .in(
          "device_id",
          nextDevices.map((device) => device.id),
        );
      setDeviceProducts(
        Object.fromEntries(
          (assignments ?? []).map((row) => [row.device_id, row.product_key ?? null]),
        ),
      );
    }
    setLoadError(null);
    setLoading(false);
    void loadChipState(empresaId);
  };

  // Aquecimento e grupo de chips: se algum não abrir (sem permissão, por exemplo), a lista dos
  // chips continua valendo, só sem as ações que dependem dele.
  const loadChipState = async (targetEmpresaId: string | null) => {
    if (!targetEmpresaId) {
      setWarmup(null);
      setPool(null);
      return;
    }
    const [warmupResult, poolResult] = await Promise.allSettled([
      fetchWarmupOverview(targetEmpresaId),
      fetchChipPoolOverview(targetEmpresaId),
    ]);
    setWarmup(warmupResult.status === "fulfilled" ? warmupResult.value : null);
    setPool(poolResult.status === "fulfilled" ? poolResult.value : null);
  };

  useEffect(() => {
    fetchDevices();
  }, []);

  // Acompanhar sem recarregar a tela: a cada 20 s, só o estado de conexão dos chips que ainda
  // não conectaram (útil no celular, onde a tela é só para acompanhar a conexão em lote).
  useEffect(() => {
    const timer = window.setInterval(async () => {
      if (document.visibilityState === "hidden") return;
      const waiting = devices.filter((device) => device.status !== "connected").map((d) => d.id);
      if (waiting.length === 0) return;
      const { data } = await supabase
        .from("devices")
        .select("id, status, phone_number")
        .in("id", waiting);
      if (!data?.length) return;
      const next = new Map(data.map((row) => [row.id, row]));
      setDevices((current) =>
        current.map((device) => {
          const row = next.get(device.id);
          return row ? { ...device, status: row.status, phone_number: row.phone_number } : device;
        }),
      );
    }, 20_000);
    return () => window.clearInterval(timer);
  }, [devices]);

  const reloadAfterBatch = useCallback(async () => {
    await fetchDevices(true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const selectedEmpresaId = user ? getSelectedEmpresaId(user.id) : null;
  const chipViews = buildChipViews({ devices, warmup, pool });
  const chipCounts = countChips(chipViews);
  const warmupBadge = autoWarmupBadge(warmup);

  const askAction = (deviceId: string, action: ChipAction) => {
    const view = chipViews.find((row) => row.deviceId === deviceId);
    if (!view) return;
    if (action === "reconnect") {
      const device = devices.find((row) => row.id === deviceId);
      if (device) setQrDevice(device);
      return;
    }
    setPending({ action, view });
  };

  const confirmAction = async (input: { note: string; inWarmup?: boolean }) => {
    if (!pending || !selectedEmpresaId) return;
    setActing(true);
    try {
      const message = await runChipAction({
        action: pending.action,
        view: pending.view,
        empresaId: selectedEmpresaId,
        warmup,
        pool,
        note: input.note,
        inWarmup: input.inWarmup,
      });
      toast.success(message);
      setPending(null);
      await loadChipState(selectedEmpresaId);
    } catch (error) {
      toast.error(describeError(error, "Não foi possível concluir."));
    } finally {
      setActing(false);
    }
  };

  // Link "Reconectar por QR" vindo da campanha: /devices?reconectar=<id>.
  useEffect(() => {
    const deviceId = reconnectDeviceFromSearch(searchParams);
    if (!deviceId || loading) return;
    const target = devices.find((device) => device.id === deviceId);
    if (target) setQrDevice(target);
    const next = new URLSearchParams(searchParams);
    next.delete("reconectar");
    setSearchParams(next, { replace: true });
  }, [devices, loading, searchParams, setSearchParams]);

  const setDeviceProduct = async (deviceId: string, productKey: string) => {
    if (!user) return;
    const empresaId = getSelectedEmpresaId(user.id);
    if (!empresaId) return toast.error("Selecione uma operação antes de definir o produto");
    setSavingProduct(true);
    const { error } = await evaRpc("eva_set_device_product", {
      p_device_id: deviceId,
      p_empresa_id: empresaId,
      p_product_key: productKey,
    });
    setSavingProduct(false);
    if (error)
      return toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
    setDeviceProducts((current) => ({ ...current, [deviceId]: productKey }));
    toast.success("Produto do chip atualizado");
  };

  // Polling for connecting devices
  useEffect(() => {
    if (!manageDevice || manageDevice.status !== "connecting") return;
    const interval = setInterval(async () => {
      try {
        const res = await supabase.functions.invoke("device-status", {
          body: { device_id: manageDevice.id },
        });
        if (res.data?.status) {
          setManageDevice((prev) => (prev ? { ...prev, ...res.data } : prev));
          setDevices((prev) =>
            prev.map((d) => (d.id === manageDevice.id ? { ...d, ...res.data } : d)),
          );
          if (res.data.status === "connected") {
            toast.success("Chip conectado!");
          }
        }
      } catch {
        // Polling is best effort; the next interval retries transient failures.
      }
    }, 5000);
    return () => clearInterval(interval);
  }, [manageDevice?.id, manageDevice?.status]);

  // Refresh expiring QR/pairing codes while connecting
  useEffect(() => {
    if (!manageDevice || manageDevice.status !== "connecting") return;
    const interval = setInterval(
      async () => {
        await connectDevice(manageDevice.id, connectionMethod === "pair" ? phoneHint : undefined);
      },
      manageDevice.provider === "uazapi" ? 40000 : 30000,
    );
    return () => clearInterval(interval);
  }, [manageDevice?.id, manageDevice?.status, manageDevice?.provider, connectionMethod, phoneHint]);

  // Load linked agents when managing a device (via agent_devices pool)
  useEffect(() => {
    if (!manageDevice) {
      setLinkedAgents([]);
      return;
    }
    supabase
      .from("agent_devices")
      .select("lifecycle, agents(id, name, status)")
      .eq("device_id", manageDevice.id)
      .then(({ data }) => {
        const agents = (data ?? [])
          .map((r: any) => (Array.isArray(r.agents) ? r.agents[0] : r.agents))
          .filter(Boolean);
        setLinkedAgents(agents);
      });
  }, [manageDevice?.id]);

  const runDiagnostics = async () => {
    if (!manageDevice) return;
    setCheckingDiagnostics(true);
    setDiagnostic(null);
    const { data, error } = await supabase.functions.invoke("device-diagnostics", {
      body: { device_id: manageDevice.id },
    });
    setCheckingDiagnostics(false);
    if (error || !data?.diagnostic) {
      toast.error(describeError(error, "Não foi possível verificar o chip."));
      return;
    }
    setDiagnostic(data.diagnostic as DeviceDiagnostic);
    await fetchDevices();
  };

  const handleAdd = async () => {
    if (!user) return;
    const empresaId = getSelectedEmpresaId(user.id);
    if (!empresaId) {
      toast.error("Selecione uma operação antes de cadastrar o chip");
      return;
    }
    if (!form.name || !form.instance_name) {
      toast.error("Selecione uma instância e informe o nome do chip");
      return;
    }
    setSaving(true);

    const registration = await supabase.functions.invoke("device-register", {
      body: {
        empresa_id: empresaId,
        provider: form.provider,
        name: form.name,
        instance_name: form.instance_name,
      },
    });
    if (registration.error || !registration.data?.device) {
      toast.error(describeError(registration.error, "Não foi possível registrar o chip"));
      setSaving(false);
      return;
    }
    toast.success("Chip adicionado!");
    setAddOpen(false);
    setForm({ provider: "evolution", name: "", api_url: "", credential: "", instance_name: "" });
    setSaving(false);
    await fetchDevices();
    const registeredDevice = registration.data.device as Device;
    setManageDevice(registeredDevice);
    await connectDevice(registeredDevice.id);
  };

  const handleCreateNew = async () => {
    if (!user) return;
    const empresaId = getSelectedEmpresaId(user.id);
    if (!empresaId) {
      toast.error("Selecione uma operação antes de criar o chip");
      return;
    }
    if (!createForm.name.trim()) {
      toast.error("Informe um nome para o chip");
      return;
    }
    setCreating(true);
    try {
      const { data, error } = await supabase.functions.invoke("device-create-instance", {
        body: {
          provider: createForm.provider,
          name: createForm.name.trim(),
          empresa_id: empresaId,
        },
      });
      if (error) throw error;
      const payload = data as { device?: Device; error?: string; hint?: string };
      if (payload?.error)
        throw new Error(payload.hint ? `${payload.error} — ${payload.hint}` : payload.error);
      if (!payload?.device) throw new Error("Resposta inválida do servidor");
      toast.success("Instância criada! Gerando QR...");
      setAddOpen(false);
      setCreateForm({ provider: "evolution", name: "" });
      await fetchDevices();
      setManageDevice(payload.device);
      await connectDevice(payload.device.id);
    } catch (e: any) {
      toast.error(describeError(e, "Erro ao criar instância"));
    } finally {
      setCreating(false);
    }
  };

  const connectDevice = async (deviceId: string, pairingPhone?: string) => {
    setConnecting(true);
    try {
      const res = await supabase.functions.invoke("device-connect", {
        body: {
          device_id: deviceId,
          ...(pairingPhone?.trim() ? { phoneHint: pairingPhone.trim() } : {}),
        },
      });
      if (res.error) throw new Error(res.error.message);
      if (res.data) {
        setManageDevice((prev) => (prev ? { ...prev, ...res.data } : prev));
        setDevices((prev) => prev.map((d) => (d.id === deviceId ? { ...d, ...res.data } : d)));
      }
    } catch (e: any) {
      toast.error(describeError(e, "Erro ao conectar"));
    }
    setConnecting(false);
  };

  const disconnectDevice = async () => {
    if (!manageDevice) return;
    try {
      const res = await supabase.functions.invoke("device-disconnect", {
        body: { device_id: manageDevice.id },
      });
      if (res.error) throw new Error(res.error.message);
      const updated = {
        ...manageDevice,
        status: "disconnected",
        phone_number: null,
        qr_code: null,
        pair_code: null,
      };
      setManageDevice(updated);
      setDevices((prev) => prev.map((d) => (d.id === updated.id ? updated : d)));
      toast.success("Chip desconectado");
    } catch (e: any) {
      toast.error(describeError(e, "Não foi possível concluir."));
    }
  };

  const handleDelete = async () => {
    if (!deleteDevice) return;
    const { error } = await supabase.from("devices").delete().eq("id", deleteDevice.id);
    if (error) {
      toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
      return;
    }
    toast.success("Chip excluído");
    setDeleteDevice(null);
    setManageDevice(null);
    fetchDevices();
  };

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Infraestrutura de envio"
        title="Chips"
        description="Os números de WhatsApp da Eva. Veja quem está vendendo, quem está aquecendo e quem precisa de você. A Eva decide o papel de cada chip."
        meta={[
          { label: "Chips", value: String(chipCounts.total) },
          { label: "Vendendo", value: String(chipCounts.selling), tone: "success" },
          { label: "Aquecendo", value: String(chipCounts.warming) },
          {
            label: "Precisam de atenção",
            value: String(chipCounts.attention),
            tone: chipCounts.attention > 0 ? "danger" : undefined,
          },
        ]}
        actions={
          <div className="flex flex-wrap gap-2">
            <Button asChild variant="outline">
              <Link to={SALVY_HREF}>Ajustar na Salvy</Link>
            </Button>
            <Button
              variant="outline"
              className="hidden md:inline-flex"
              onClick={() => setBatchOpen(true)}
            >
              <Layers className="mr-2 h-4 w-4" />
              Adicionar vários
            </Button>
            <Button onClick={() => setAddOpen(true)}>
              <Plus className="mr-2 h-4 w-4" />
              Adicionar chip
            </Button>
          </div>
        }
      />
      <TelasJuntadas parentHref="/devices" />

      {warmupBadge ? (
        <div>
          {warmupBadge.on ? (
            <Badge variant="outline" className="rounded-full px-3 py-1 text-xs">
              {warmupBadge.label}
            </Badge>
          ) : (
            <Link
              to={AUTO_WARMUP_HREF}
              className="inline-flex rounded-full border border-warning/40 bg-warning/10 px-3 py-1 text-xs font-medium text-warning hover:bg-warning/20"
            >
              {warmupBadge.label}
            </Link>
          )}
        </div>
      ) : null}

      {selectedEmpresaId && !loading && !loadError && chipViews.length > 0 ? (
        <ChipBatchBar
          empresaId={selectedEmpresaId}
          canManage={warmup?.ownerCanManage === true || pool?.ownerCanManage === true}
          views={chipViews}
          warmup={warmup}
          pool={pool}
          deviceProducts={deviceProducts}
          onQueue={(ids) => setQueueIds(ids)}
          onChanged={() => void fetchDevices(true)}
        />
      ) : null}

      {loading ? (
        <div className="flex justify-center py-12">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </div>
      ) : loadError ? (
        <ErrorState
          code="FALHA AO CARREGAR"
          title="Não foi possível carregar os chips"
          description="A conexão dos seus números não foi alterada. Tente atualizar a lista novamente."
          actions={[{ label: "Tentar novamente", onClick: () => void fetchDevices() }]}
        />
      ) : devices.length === 0 ? (
        <EmptyState
          icon={Smartphone}
          title="Nenhum chip ainda"
          description="Adicione um WhatsApp para a Eva conectar, aquecer e usar nas conversas e campanhas."
          action={
            <Button onClick={() => setAddOpen(true)}>
              <Plus className="mr-2 h-4 w-4" />
              Adicionar chip
            </Button>
          }
        />
      ) : (
        <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
          {chipViews.map((view) => {
            const device = devices.find((row) => row.id === view.deviceId);
            return (
              <ChipCard
                key={view.deviceId}
                view={view}
                busy={acting}
                onOpen={() => device && setManageDevice(device)}
                onAction={(action) => askAction(view.deviceId, action)}
              />
            );
          })}
        </div>
      )}

      {selectedEmpresaId && !loading && !loadError ? (
        <Collapsible className="space-y-4">
          <CollapsibleTrigger asChild>
            <Button variant="outline" className="min-h-10">
              Como a Eva distribui os envios
            </Button>
          </CollapsibleTrigger>
          <CollapsibleContent className="space-y-4">
            <ChipPoolCard empresaId={selectedEmpresaId} showChips={false} />
            <ChipRouterCard empresaId={selectedEmpresaId} />
            <CustomerTypeAgentsCard empresaId={selectedEmpresaId} />
          </CollapsibleContent>
        </Collapsible>
      ) : null}

      <ChipBatchAddDialog
        open={batchOpen}
        empresaId={selectedEmpresaId}
        existingNames={devices.map((device) => device.name)}
        onOpenChange={setBatchOpen}
        onCreated={() => void reloadAfterBatch()}
        onStartQueue={(ids) => setQueueIds(ids)}
      />
      {queueIds ? (
        <ChipQrQueue
          ids={queueIds}
          devices={devices}
          onDeviceChange={patchDevice}
          onClose={() => {
            setQueueIds(null);
            void fetchDevices(true);
          }}
        />
      ) : null}

      <ChipActionDialog
        request={pending}
        requiredDays={warmup?.requiredDays ?? 7}
        busy={acting}
        onCancel={() => setPending(null)}
        onConfirm={(input) => void confirmAction(input)}
      />

      {/* Add Device Dialog */}
      <Dialog open={addOpen} onOpenChange={setAddOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Adicionar chip</DialogTitle>
            <DialogDescription>
              Crie uma nova instância ou selecione uma existente
            </DialogDescription>
          </DialogHeader>
          <Tabs
            value={addMode}
            onValueChange={(v) => setAddMode(v as "create" | "existing")}
            className="space-y-4"
          >
            <TabsList className="grid w-full grid-cols-2">
              <TabsTrigger value="create">Criar nova</TabsTrigger>
              <TabsTrigger value="existing">Selecionar existente</TabsTrigger>
            </TabsList>

            <TabsContent value="create" className="space-y-4">
              <div className="space-y-2">
                <Label>Provedor</Label>
                <Select
                  value={createForm.provider}
                  onValueChange={(provider: "evolution" | "uazapi") =>
                    setCreateForm({ ...createForm, provider })
                  }
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="evolution">Evolution API</SelectItem>
                    <SelectItem value="uazapi">Uazapi</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>Nome do chip</Label>
                <Input
                  value={createForm.name}
                  onChange={(e) => setCreateForm({ ...createForm, name: e.target.value })}
                  placeholder="Ex: WhatsApp Vendas"
                />
                <p className="text-xs text-muted-foreground">
                  A instância será criada automaticamente no provedor. Depois de criar, você poderá
                  escanear o QR Code
                  {createForm.provider === "uazapi" ? " ou usar o código de pareamento" : ""}.
                </p>
              </div>
              <DialogFooter>
                <Button variant="outline" onClick={() => setAddOpen(false)}>
                  Cancelar
                </Button>
                <Button onClick={handleCreateNew} disabled={creating}>
                  {creating ? "Criando..." : "Criar e conectar"}
                </Button>
              </DialogFooter>
            </TabsContent>

            <TabsContent value="existing" className="space-y-4">
              <div className="space-y-2">
                <Label>Provedor</Label>
                <Select
                  value={form.provider}
                  onValueChange={(provider: "evolution" | "uazapi") =>
                    setForm({ ...form, provider, credential: "" })
                  }
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="evolution">Evolution API</SelectItem>
                    <SelectItem value="uazapi">Uazapi</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>Nome do chip</Label>
                <Input
                  value={form.name}
                  onChange={(e) => setForm({ ...form, name: e.target.value })}
                  placeholder="Ex: WhatsApp Vendas"
                />
              </div>
              <div className="space-y-2">
                <div className="flex items-center justify-between">
                  <Label>Instância</Label>
                  <button
                    type="button"
                    className="text-xs text-muted-foreground underline"
                    onClick={() => loadProviderInstances(form.provider)}
                  >
                    Recarregar
                  </button>
                </div>
                {loadingInstances ? (
                  <div className="flex items-center text-sm text-muted-foreground gap-2">
                    <RefreshCw className="h-4 w-4 animate-spin" /> Carregando instâncias...
                  </div>
                ) : (providerInstances?.instances?.length ?? 0) === 0 ? (
                  <div className="space-y-1 text-sm text-muted-foreground">
                    <p>Nenhuma instância encontrada.</p>
                    {instancesError && <p className="text-destructive">{instancesError}</p>}
                  </div>
                ) : (
                  <Select
                    value={form.instance_name}
                    onValueChange={(value) => {
                      const inst = providerInstances!.instances.find((i) => i.name === value);
                      if (!inst) return;
                      setForm({
                        ...form,
                        instance_name: inst.name,
                        name: form.name || (inst.profileName ?? inst.name),
                      });
                    }}
                  >
                    <SelectTrigger>
                      <SelectValue placeholder="Selecione uma instância" />
                    </SelectTrigger>
                    <SelectContent>
                      {providerInstances!.instances.map((i) => (
                        <SelectItem key={i.name} value={i.name}>
                          {i.name} {i.profileName ? `· ${i.profileName}` : ""} — {i.status}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                )}
              </div>
              <DialogFooter>
                <Button variant="outline" onClick={() => setAddOpen(false)}>
                  Cancelar
                </Button>
                <Button onClick={handleAdd} disabled={saving}>
                  {saving ? "Salvando..." : "Salvar e conectar"}
                </Button>
              </DialogFooter>
            </TabsContent>
          </Tabs>
        </DialogContent>
      </Dialog>

      {/* Manage Device Dialog */}
      <Dialog open={!!manageDevice} onOpenChange={(open) => !open && setManageDevice(null)}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{manageDevice?.name}</DialogTitle>
            <DialogDescription>Detalhes e conexão deste chip</DialogDescription>
          </DialogHeader>
          {manageDevice && (
            <div className="space-y-4">
              <div className="flex items-center gap-2">
                <Badge variant="secondary" className={statusConfig[manageDevice.status]?.color}>
                  {statusConfig[manageDevice.status]?.label}
                </Badge>
                {manageDevice.phone_number && (
                  <span className="text-sm text-muted-foreground">{manageDevice.phone_number}</span>
                )}
              </div>

              <div className="space-y-2 rounded-lg border p-3">
                <Label>Produto deste chip</Label>
                <Select
                  value={deviceProducts[manageDevice.id] ?? "unassigned"}
                  onValueChange={(value) =>
                    value !== "unassigned" && setDeviceProduct(manageDevice.id, value)
                  }
                  disabled={savingProduct}
                >
                  <SelectTrigger>
                    <SelectValue placeholder="Defina o produto" />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="unassigned" disabled>
                      Defina o produto
                    </SelectItem>
                    {Object.entries(productLabels).map(([key, label]) => (
                      <SelectItem key={key} value={key}>
                        {label}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <p className="text-xs text-muted-foreground">
                  Campanhas e novas conversas só usam o produto definido neste chip.
                </p>
              </div>

              {manageDevice.status === "connecting" &&
                manageDevice.provider !== "uazapi" &&
                manageDevice.qr_code && (
                  <div className="flex flex-col items-center gap-3 p-4 border rounded-lg bg-card">
                    <QrCode className="h-5 w-5 text-muted-foreground" />
                    <img
                      src={
                        manageDevice.qr_code.startsWith("data:")
                          ? manageDevice.qr_code
                          : `data:image/png;base64,${manageDevice.qr_code}`
                      }
                      alt="QR Code"
                      className="w-64 h-64 object-contain"
                    />
                    <p className="text-xs text-muted-foreground text-center">
                      Abra o WhatsApp → Dispositivos conectados → Escanear QR
                    </p>
                  </div>
                )}

              {manageDevice.provider === "uazapi" && manageDevice.status === "connecting" && (
                <Tabs
                  value={connectionMethod}
                  onValueChange={(value) => setConnectionMethod(value as "qr" | "pair")}
                  className="space-y-3"
                >
                  <TabsList className="grid w-full grid-cols-2">
                    <TabsTrigger value="qr">QR Code</TabsTrigger>
                    <TabsTrigger value="pair">Código de pareamento</TabsTrigger>
                  </TabsList>
                  <TabsContent value="qr">
                    <div className="flex min-h-72 flex-col items-center justify-center gap-3 rounded-lg border bg-background p-4">
                      {manageDevice.qr_code ? (
                        <img
                          src={manageDevice.qr_code}
                          alt="QR Code para conectar o WhatsApp"
                          className="h-64 w-64 object-contain"
                        />
                      ) : (
                        <RefreshCw className="h-8 w-8 animate-spin text-muted-foreground" />
                      )}
                      <p className="text-center text-xs text-muted-foreground">
                        Abra o WhatsApp → Aparelhos conectados → Conectar um aparelho → escaneie
                      </p>
                    </div>
                  </TabsContent>
                  <TabsContent value="pair" className="space-y-3">
                    <div className="space-y-2">
                      <Label htmlFor="pairing-phone">Número do WhatsApp (opcional)</Label>
                      <Input
                        id="pairing-phone"
                        inputMode="tel"
                        value={phoneHint}
                        onChange={(event) => setPhoneHint(event.target.value.replace(/\D/g, ""))}
                        placeholder="5511999999999"
                      />
                    </div>
                    {manageDevice.pair_code && (
                      <div className="space-y-3 rounded-lg border bg-muted/40 p-5 text-center">
                        <p className="font-mono text-3xl font-bold tracking-widest text-foreground">
                          {manageDevice.pair_code}
                        </p>
                        <p className="text-xs text-muted-foreground">
                          No WhatsApp toque em Conectar com número de telefone e digite este código
                        </p>
                      </div>
                    )}
                  </TabsContent>
                  <Button
                    className="w-full"
                    onClick={() =>
                      connectDevice(
                        manageDevice.id,
                        connectionMethod === "pair" ? phoneHint : undefined,
                      )
                    }
                    disabled={connecting || (connectionMethod === "pair" && !phoneHint)}
                  >
                    <Wifi className="mr-2 h-4 w-4" />
                    {connecting ? "Conectando..." : "Conectar"}
                  </Button>
                </Tabs>
              )}

              {manageDevice.status === "connected" && (
                <div className="flex gap-2">
                  <Button variant="outline" size="sm" onClick={disconnectDevice}>
                    <WifiOff className="mr-1 h-3 w-3" />
                    Desconectar
                  </Button>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => connectDevice(manageDevice.id)}
                    disabled={connecting}
                  >
                    <RefreshCw className="mr-1 h-3 w-3" />
                    Reconectar
                  </Button>
                </div>
              )}

              {(manageDevice.status === "disconnected" || manageDevice.status === "error") && (
                <Button
                  onClick={() =>
                    connectDevice(
                      manageDevice.id,
                      manageDevice.provider === "uazapi" && connectionMethod === "pair"
                        ? phoneHint
                        : undefined,
                    )
                  }
                  disabled={connecting}
                >
                  <Wifi className="mr-1 h-4 w-4" />
                  {connecting ? "Conectando..." : "Conectar"}
                </Button>
              )}

              {linkedAgents.length > 0 && (
                <div className="space-y-2">
                  <p className="text-sm font-medium">Agentes vinculados:</p>
                  {linkedAgents.map((a) => (
                    <div key={a.id} className="flex items-center gap-2 text-sm">
                      <Bot className="h-3 w-3 text-muted-foreground" />
                      <span>{a.name}</span>
                      <Badge variant="outline" className="text-xs">
                        {a.status}
                      </Badge>
                    </div>
                  ))}
                </div>
              )}

              <div className="space-y-2 border-t pt-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div>
                    <p className="text-sm font-medium">Saúde da conexão</p>
                    <p className="text-xs text-muted-foreground">
                      Consulta o estado real do chip sem enviar mensagens.
                    </p>
                  </div>
                  <Button
                    variant="outline"
                    size="sm"
                    disabled={checkingDiagnostics}
                    onClick={runDiagnostics}
                  >
                    <Activity className="mr-1 h-3 w-3" />
                    {checkingDiagnostics ? "Verificando..." : "Verificar conexão"}
                  </Button>
                </div>
                {diagnostic && (
                  <div
                    className={`rounded-lg border p-3 text-xs ${
                      diagnostic.can_send
                        ? "border-success/30 bg-success/10"
                        : "border-warning/30 bg-warning/10"
                    }`}
                  >
                    <div className="flex items-center gap-2">
                      {diagnostic.can_send ? (
                        <ShieldCheck className="h-4 w-4 text-success" />
                      ) : (
                        <ShieldAlert className="h-4 w-4 text-warning" />
                      )}
                      <strong>
                        {diagnostic.can_send ? "Pronto para enviar" : "Envio indisponível"}
                      </strong>
                      <Badge variant="outline" className="ml-auto text-[10px]">
                        {diagnosticCategoryLabels[diagnostic.category] ?? diagnostic.category}
                      </Badge>
                    </div>
                    <p className="mt-2 text-muted-foreground">{diagnostic.message}</p>
                    <div className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-muted-foreground">
                      <span>Estado: {diagnostic.provider_status || diagnostic.state}</span>
                      <span>Latência: {diagnostic.latency_ms} ms</span>
                      {diagnostic.version && <span>Versão: {diagnostic.version}</span>}
                      <span>
                        Verificado: {new Date(diagnostic.checked_at).toLocaleString("pt-BR")}
                      </span>
                    </div>
                  </div>
                )}
              </div>

              <div className="border-t pt-3 space-y-2">
                <Button
                  variant="outline"
                  size="sm"
                  disabled={checkingWebhook}
                  onClick={async () => {
                    setCheckingWebhook(true);
                    setWebhookInfo(null);
                    try {
                      const res = await supabase.functions.invoke("check-webhook", {
                        body: { device_id: manageDevice.id },
                      });
                      if (res.data) setWebhookInfo(res.data);
                      else toast.error("Erro ao verificar webhook");
                    } catch {
                      toast.error("Erro ao verificar");
                    }
                    setCheckingWebhook(false);
                  }}
                >
                  <Search className="mr-1 h-3 w-3" />
                  {checkingWebhook ? "Verificando..." : "Verificar webhook"}
                </Button>
                {webhookInfo && (
                  <div
                    className={`text-xs p-2 rounded border ${webhookInfo.is_correct ? "border-success/30 bg-success/10" : "border-destructive/30 bg-destructive/10"}`}
                  >
                    <p>
                      <strong>Status:</strong>{" "}
                      {webhookInfo.is_correct
                        ? "✅ Configurado corretamente"
                        : "❌ Incorreto ou ausente"}
                    </p>
                    <p className="truncate">
                      <strong>URL atual:</strong> {webhookInfo.current_url || "Nenhuma"}
                    </p>
                    {!webhookInfo.is_correct && (
                      <p className="truncate">
                        <strong>Esperado:</strong> {webhookInfo.expected_url}
                      </p>
                    )}
                    {!webhookInfo.is_correct && (
                      <Button
                        variant="outline"
                        size="sm"
                        className="mt-2 border-warning/50 text-warning hover:bg-warning/10"
                        onClick={async () => {
                          try {
                            toast.info("Corrigindo webhook...");
                            const fix = await supabase.functions.invoke("device-connect", {
                              body: { device_id: manageDevice.id },
                            });
                            if (fix.error) throw new Error(fix.error.message);
                            const res = await supabase.functions.invoke("check-webhook", {
                              body: { device_id: manageDevice.id },
                            });
                            if (res.data) {
                              setWebhookInfo(res.data);
                              if (res.data.is_correct) toast.success("Webhook corrigido!");
                              else toast.error("Webhook ainda incorreto");
                            }
                          } catch {
                            toast.error("Erro ao corrigir webhook");
                          }
                        }}
                      >
                        <RefreshCw className="mr-1 h-3 w-3" />
                        Corrigir webhook
                      </Button>
                    )}
                  </div>
                )}
              </div>

              <Button
                variant="destructive"
                size="sm"
                onClick={() => {
                  setDeleteDevice(manageDevice);
                  setManageDevice(null);
                }}
              >
                <Trash2 className="mr-1 h-3 w-3" />
                Excluir chip
              </Button>
            </div>
          )}
        </DialogContent>
      </Dialog>

      <ChipQrReconnectDialog
        device={qrDevice}
        onOpenChange={(open) => {
          if (!open) setQrDevice(null);
        }}
        onDeviceChange={patchDevice}
      />

      {/* Delete Confirmation */}
      <AlertDialog open={!!deleteDevice} onOpenChange={(open) => !open && setDeleteDevice(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Excluir chip?</AlertDialogTitle>
            <AlertDialogDescription>
              O chip será removido e os agentes vinculados serão desvinculados. Esta ação não pode
              ser desfeita.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction onClick={handleDelete}>Excluir</AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

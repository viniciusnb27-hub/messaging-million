import { useAgentStore } from "@/stores/agentStore";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Checkbox } from "@/components/ui/checkbox";
import { Badge } from "@/components/ui/badge";
import { Headphones, Send, Smartphone } from "lucide-react";
import { useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Link } from "react-router-dom";
import { cn } from "@/lib/utils";

type Device = {
  id: string;
  name: string;
  phone_number: string | null;
  status: string;
  provider: string;
  instance_name: string;
};

export function WizardStep1() {
  const { wizardData, updateWizardData } = useAgentStore();
  const [devices, setDevices] = useState<Device[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    supabase
      .from("devices")
      .select("id, name, phone_number, status, provider, instance_name")
      .eq("status", "connected")
      .then(({ data }) => {
        setDevices((data as Device[]) ?? []);
        setLoading(false);
      });
  }, []);

  const selectedIds = wizardData.device_ids || [];
  const configs = wizardData.device_configs || {};

  const toggleDevice = (device: Device, checked: boolean) => {
    const current = new Set(selectedIds);
    const nextConfigs = { ...configs };
    if (checked) {
      current.add(device.id);
      if (!nextConfigs[device.id]) nextConfigs[device.id] = { weight: 1, daily_limit: 200 };
    } else {
      current.delete(device.id);
      delete nextConfigs[device.id];
    }
    updateWizardData({ device_ids: Array.from(current), device_configs: nextConfigs });
  };

  const updateConfig = (
    deviceId: string,
    patch: Partial<{ weight: number; daily_limit: number }>,
  ) => {
    const next = {
      ...configs,
      [deviceId]: { ...(configs[deviceId] || { weight: 1, daily_limit: 200 }), ...patch },
    };
    updateWizardData({ device_configs: next });
  };

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-2 gap-4">
        <Card
          className={`cursor-pointer transition-all ${wizardData.type === "receptive" ? "border-primary ring-2 ring-primary/20" : "hover:border-primary/30"}`}
          onClick={() => updateWizardData({ type: "receptive" })}
        >
          <CardContent className="flex flex-col items-center p-6 text-center">
            <Headphones className="h-10 w-10 text-primary mb-3" />
            <h3 className="font-semibold">Receptivo</h3>
            <p className="text-xs text-muted-foreground mt-1">
              Responde leads que entram em contato
            </p>
          </CardContent>
        </Card>
        <Card
          className={`cursor-pointer transition-all ${wizardData.type === "prospecting" ? "border-primary ring-2 ring-primary/20" : "hover:border-primary/30"}`}
          onClick={() => updateWizardData({ type: "prospecting" })}
        >
          <CardContent className="flex flex-col items-center p-6 text-center">
            <Send className="h-10 w-10 text-primary mb-3" />
            <h3 className="font-semibold">Prospecção</h3>
            <p className="text-xs text-muted-foreground mt-1">Aborda contatos de uma lista fria</p>
          </CardContent>
        </Card>
      </div>

      <div className="space-y-4">
        <div className="space-y-2">
          <Label>Nome do agente</Label>
          <Input
            value={wizardData.name}
            onChange={(e) => updateWizardData({ name: e.target.value })}
            placeholder="Ex: Agente de Vendas"
            aria-label="Nome do agente"
          />
        </div>

        <div className="space-y-2">
          <div>
            <Label>Dispositivos WhatsApp (rotação)</Label>
            <p className="text-xs text-muted-foreground mt-1">
              Selecione um ou mais números. Você pode misturar Evolution e Uazapi no mesmo pool —
              cada envio usa o provedor do próprio número.
            </p>
          </div>
          {loading ? (
            <div className="h-10 flex items-center text-sm text-muted-foreground">
              Carregando dispositivos...
            </div>
          ) : devices.length === 0 ? (
            <div className="rounded-md border border-dashed p-4 text-center space-y-2">
              <Smartphone className="h-6 w-6 mx-auto text-muted-foreground" />
              <p className="text-sm text-muted-foreground">Nenhum dispositivo conectado.</p>
              <Link to="/devices" className="text-sm text-primary hover:underline">
                Adicione um dispositivo primeiro →
              </Link>
            </div>
          ) : (
            <div className="grid gap-2">
              {devices.map((d) => {
                const checked = selectedIds.includes(d.id);
                const cfg = configs[d.id] || { weight: 1, daily_limit: 200 };
                return (
                  <div
                    key={d.id}
                    className={cn(
                      "rounded-lg border p-3 transition-colors",
                      checked && "border-primary bg-primary/5",
                    )}
                  >
                    <label className="flex items-center gap-3 cursor-pointer">
                      <Checkbox
                        checked={checked}
                        onCheckedChange={(v) => toggleDevice(d, v === true)}
                      />

                      <span className="min-w-0 flex-1">
                        <span className="block truncate text-sm font-medium">{d.name}</span>
                        <span className="block truncate text-xs text-muted-foreground">
                          {d.phone_number || d.instance_name} ·{" "}
                          {d.provider === "uazapi" ? "Uazapi" : "Evolution"}
                        </span>
                      </span>
                      {checked && <Badge variant="secondary">Ativo</Badge>}
                    </label>

                    {checked && (
                      <div className="mt-3 grid grid-cols-2 gap-3 pl-7">
                        <div className="space-y-1">
                          <Label className="text-xs text-muted-foreground">Peso (prioridade)</Label>
                          <Input
                            type="number"
                            min={0.1}
                            step={0.1}
                            value={cfg.weight}
                            onChange={(e) =>
                              updateConfig(d.id, {
                                weight: Math.max(0.1, Number(e.target.value) || 1),
                              })
                            }
                            className="h-8"
                          />
                        </div>
                        <div className="space-y-1">
                          <Label className="text-xs text-muted-foreground">Limite diário</Label>
                          <Input
                            type="number"
                            min={1}
                            step={1}
                            value={cfg.daily_limit}
                            onChange={(e) =>
                              updateConfig(d.id, {
                                daily_limit: Math.max(1, parseInt(e.target.value) || 200),
                              })
                            }
                            className="h-8"
                          />
                        </div>
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </div>
    </div>
  );
}

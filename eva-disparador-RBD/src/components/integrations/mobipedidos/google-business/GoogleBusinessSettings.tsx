import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ConfirmAction } from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { formatDateTime } from "@/lib/eva/ads-integrations";
import {
  deleteGoogleSpecialDay,
  disconnectGoogle,
  GOOGLE_STATUS_LABEL,
  googleActionMessage,
  googleErrorText,
  googleOrderLink,
  nationalHolidays,
  setGoogleSpecialDay,
  startGoogleConnection,
  updateGoogleSettings,
  type GoogleConnection,
  type GoogleOverview,
  type GoogleSettings,
} from "@/lib/eva/mobipedidos-google-business";
import { Line } from "../../IntegrationSettingsPanels";

const STATUS_TONE = {
  disconnected: "neutral",
  pending: "warning",
  connected: "success",
  error: "danger",
} as const;

const SYNC_OPTIONS: { key: keyof GoogleSettings; label: string }[] = [
  { key: "sync_hours", label: "Horário de funcionamento (com feriados)" },
  { key: "sync_phone", label: "Telefone" },
  { key: "sync_menu_link", label: "Link do cardápio" },
  { key: "sync_order_link", label: "Botão “Pedir online”" },
];

export function GoogleBusinessSettings({
  restaurantId,
  overview,
}: {
  restaurantId: string;
  overview: GoogleOverview;
}) {
  const client = useQueryClient();
  const connection: GoogleConnection | null = overview.connection;
  const [phone, setPhone] = useState(connection?.phone ?? "");
  const [account, setAccount] = useState(connection?.google_account_name ?? "");
  const [location, setLocation] = useState(connection?.google_location_name ?? "");
  const [dayText, setDayText] = useState("");
  const [labelText, setLabelText] = useState("");

  const refresh = () => client.invalidateQueries({ queryKey: ["eva-google-business"] });
  const onError = (error: unknown) => toast.error(googleActionMessage(error));
  const save = useMutation({
    mutationFn: (settings: GoogleSettings) => updateGoogleSettings(restaurantId, settings),
    onSuccess: () => {
      toast.success("Configuração salva.");
      return refresh();
    },
    onError,
  });
  const connect = useMutation({
    mutationFn: () => startGoogleConnection(restaurantId),
    onSuccess: (url) => {
      window.location.href = url;
    },
    onError,
  });
  const disconnect = useMutation({
    mutationFn: () => disconnectGoogle(restaurantId),
    onSuccess: refresh,
    onError,
  });
  const addDay = useMutation({
    mutationFn: (input: { day: string; label: string | null }) =>
      setGoogleSpecialDay(restaurantId, {
        day: input.day,
        closed: true,
        opens_at: null,
        closes_at: null,
        label: input.label,
      }),
    onSuccess: () => {
      setDayText("");
      setLabelText("");
      return refresh();
    },
    onError,
  });
  const removeDay = useMutation({
    mutationFn: (day: string) => deleteGoogleSpecialDay(restaurantId, day),
    onSuccess: refresh,
    onError,
  });

  const flagOff = !overview.flag_enabled;
  const status = connection?.status ?? "disconnected";
  const upcoming = nationalHolidays(new Date().getFullYear()).filter(
    (h) => h.day >= new Date().toISOString().slice(0, 10),
  );

  return (
    <div className="space-y-4">
      <GlassCard className="min-w-0 space-y-3 p-5" data-testid="google-business-connection">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <h3 className="text-base font-semibold">Conexão com o Google</h3>
          <StatusBadge tone={STATUS_TONE[status]}>{GOOGLE_STATUS_LABEL[status]}</StatusBadge>
        </div>
        {flagOff ? (
          <p className="text-sm text-muted-foreground">
            Integração desligada. A conexão só fica disponível quando a Diretoria liga a integração.
          </p>
        ) : null}
        <div>
          <Line
            label="Local do Google"
            value={connection?.google_location_name ?? "Não informado"}
          />
          <Line
            label="Última sincronização"
            value={formatDateTime(connection?.last_sync_at, "Nunca")}
          />
          {connection?.last_error_code ? (
            <Line label="Última falha" value={googleErrorText(connection.last_error_code)} />
          ) : null}
          <Line label="Link do botão de pedido" value={googleOrderLink(overview.store_slug)} />
        </div>
        <div className="flex flex-wrap gap-2">
          <Button
            className="min-h-11"
            type="button"
            disabled={flagOff || connect.isPending}
            onClick={() => connect.mutate()}
          >
            {status === "connected" ? "Reconectar" : "Conectar com o Google"}
          </Button>
          {status !== "disconnected" ? (
            <ConfirmAction
              destructive
              title="Desconectar do Google?"
              description="A loja deixa de sincronizar horário, links e avaliações e o acesso guardado é apagado. Você pode conectar de novo depois."
              confirmLabel="Desconectar"
              onConfirm={() => disconnect.mutate()}
              trigger={
                <Button
                  className="min-h-11"
                  type="button"
                  variant="outline"
                  disabled={disconnect.isPending}
                >
                  Desconectar
                </Button>
              }
            />
          ) : null}
        </div>
      </GlassCard>

      <GlassCard className="min-w-0 space-y-4 p-5" data-testid="google-business-settings">
        <h3 className="text-base font-semibold">O que sincronizar</h3>
        <div className="flex items-center justify-between gap-3">
          <Label htmlFor="google-enabled">Sincronizar esta loja com o Google</Label>
          <Switch
            id="google-enabled"
            checked={connection?.enabled ?? false}
            disabled={flagOff || save.isPending || status !== "connected"}
            onCheckedChange={(checked) => save.mutate({ enabled: checked })}
          />
        </div>
        {SYNC_OPTIONS.map((option) => (
          <div key={option.key} className="flex items-center justify-between gap-3">
            <Label htmlFor={`google-${option.key}`}>{option.label}</Label>
            <Switch
              id={`google-${option.key}`}
              checked={Boolean(connection?.[option.key as keyof GoogleConnection] ?? true)}
              disabled={save.isPending}
              onCheckedChange={(checked) => save.mutate({ [option.key]: checked })}
            />
          </div>
        ))}
        <form
          className="grid gap-3 sm:grid-cols-3"
          onSubmit={(event) => {
            event.preventDefault();
            save.mutate({
              phone,
              google_account_name: account,
              google_location_name: location,
            });
          }}
        >
          <div className="space-y-1">
            <Label htmlFor="google-phone">Telefone (com DDD)</Label>
            <Input
              id="google-phone"
              value={phone}
              onChange={(e) => setPhone(e.target.value)}
              placeholder="+5511999998888"
            />
          </div>
          <div className="space-y-1">
            <Label htmlFor="google-account">Conta do Google</Label>
            <Input
              id="google-account"
              value={account}
              onChange={(e) => setAccount(e.target.value)}
              placeholder="accounts/123"
            />
          </div>
          <div className="space-y-1">
            <Label htmlFor="google-location">Local do Google</Label>
            <Input
              id="google-location"
              value={location}
              onChange={(e) => setLocation(e.target.value)}
              placeholder="locations/456"
            />
          </div>
          <div className="sm:col-span-3">
            <Button className="min-h-11" type="submit" size="sm" disabled={save.isPending}>
              Salvar dados
            </Button>
          </div>
        </form>
      </GlassCard>

      <GlassCard className="min-w-0 space-y-3 p-5" data-testid="google-business-special-days">
        <h3 className="text-base font-semibold">Feriados e dias fechados</h3>
        <p className="text-sm text-muted-foreground">
          A loja aparece fechada no Google nestes dias. O horário semanal vem da configuração da
          loja.
        </p>
        <ul>
          {overview.special_days.map((d) => (
            <li
              key={d.day}
              className="flex items-center justify-between gap-3 border-t border-border/55 py-2 first:border-t-0"
            >
              <span className="text-sm">
                {d.day.split("-").reverse().join("/")} · {d.label ?? "Fechado"}
                {d.closed ? "" : ` · ${d.opens_at?.slice(0, 5)}–${d.closes_at?.slice(0, 5)}`}
              </span>
              <Button
                className="min-h-11"
                type="button"
                size="sm"
                variant="ghost"
                onClick={() => removeDay.mutate(d.day)}
              >
                Remover
              </Button>
            </li>
          ))}
        </ul>
        <form
          className="flex flex-wrap items-end gap-2"
          onSubmit={(event) => {
            event.preventDefault();
            if (dayText) addDay.mutate({ day: dayText, label: labelText.trim() || null });
          }}
        >
          <div className="space-y-1">
            <Label htmlFor="google-day">Data</Label>
            <Input
              id="google-day"
              type="date"
              value={dayText}
              onChange={(e) => setDayText(e.target.value)}
            />
          </div>
          <div className="space-y-1">
            <Label htmlFor="google-day-label">Motivo</Label>
            <Input
              id="google-day-label"
              value={labelText}
              maxLength={80}
              onChange={(e) => setLabelText(e.target.value)}
              placeholder="Feriado"
            />
          </div>
          <Button
            className="min-h-11"
            type="submit"
            size="sm"
            disabled={!dayText || addDay.isPending}
          >
            Fechar nesse dia
          </Button>
        </form>
        {upcoming.length > 0 ? (
          <div className="flex flex-wrap gap-2">
            {upcoming.map((h) => (
              <Button
                className="min-h-11"
                key={h.day}
                type="button"
                size="sm"
                variant="outline"
                disabled={addDay.isPending || overview.special_days.some((d) => d.day === h.day)}
                onClick={() => addDay.mutate({ day: h.day, label: h.label })}
              >
                {h.day.split("-").reverse().slice(0, 2).join("/")} {h.label}
              </Button>
            ))}
          </div>
        ) : null}
      </GlassCard>
    </div>
  );
}

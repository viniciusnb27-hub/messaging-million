import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  consumeUserRateLimit,
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
  handlePreflight,
  logEvent,
  requireUser,
} from "../_shared/request-security.ts";

function slugify(input: string) {
  const base =
    String(input || "device")
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 24) || "device";
  const suffix = Math.random().toString(36).slice(2, 6);
  return `${base}-${suffix}`;
}

function qrFromEvolution(data: any): string | null {
  const value =
    data?.qrcode?.base64 ?? data?.qrcode ?? data?.instance?.qrcode?.base64 ?? data?.base64 ?? null;
  if (typeof value !== "string" || !value) return null;
  return value.startsWith("data:image/") ? value : `data:image/png;base64,${value}`;
}

// Padrão: 10 instâncias por hora por pessoa. Para conectar um lote grande de chips (tela Chips,
// "Adicionar vários"), o dono sobe o limite pelo secret DEVICE_CREATE_INSTANCE_HOURLY_LIMIT
// (até 200) e volta ao padrão depois. Valor inválido cai no padrão.
function hourlyCreateLimit(): number {
  const raw = Number(Deno.env.get("DEVICE_CREATE_INSTANCE_HOURLY_LIMIT") ?? "");
  return Number.isInteger(raw) && raw >= 10 && raw <= 200 ? raw : 10;
}

Deno.serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  const json = (status: number, body: unknown) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) return json(401, { error: "Não autorizado" });

    const userClient = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
      { global: { headers: { Authorization: authHeader } } },
    );
    // The shared checks also refuse an inactive profile, a missing portal
    // session and a patient session.
    let user: Awaited<ReturnType<typeof requireUser>>;
    try {
      user = await requireUser(req);
    } catch (error) {
      return errorResponse(req, error);
    }

    const body = await req.json().catch(() => ({}));
    const provider: string = body?.provider;
    const displayName: string = String(body?.name || "").trim();
    let instanceName: string = String(body?.instance_name || "").trim();
    const empresaId: string = String(body?.empresa_id || "").trim();

    if (provider !== "evolution" && provider !== "uazapi") {
      return json(400, { error: "provider inválido" });
    }
    if (!displayName) return json(400, { error: "Nome do dispositivo obrigatório" });
    if (!instanceName) instanceName = slugify(displayName);
    // Without an active company assignment the device can never send, join a
    // rotation or receive a Salvy allocation, so the selected operation is
    // assigned here exactly as device-register does. It is required: an
    // instance created for no operation only spends the provider's quota.
    if (!empresaId) return json(400, { error: "Selecione a operação do dispositivo." });
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(empresaId)) {
      return json(400, { error: "empresa_id inválido" });
    }
    const { data: operations, error: operationsError } = await userClient.rpc("eva_my_operations");
    if (operationsError) {
      return json(503, { error: "Não foi possível validar a operação selecionada." });
    }
    const allowed =
      Array.isArray(operations) && operations.some((row: any) => row?.empresa_id === empresaId);
    if (!allowed) return json(403, { error: "Operação não autorizada para esta empresa." });

    const admin = createServiceClient();
    // Each call creates a real instance on the shared provider account.
    try {
      const hourlyLimit = hourlyCreateLimit();
      await consumeUserRateLimit(admin, user.id, "device-create-instance", hourlyLimit, 3600);
    } catch (error) {
      return errorResponse(req, error);
    }

    let apiUrl = "";
    let apiToken: string | null = null;
    let adminToken: string | null = null;
    let instanceToken: string | null = null;
    let qrCode: string | null = null;

    if (provider === "uazapi") {
      const rawBase = Deno.env.get("UAZAPI_URL") ?? "";
      adminToken = Deno.env.get("UAZAPI_ADMIN_TOKEN") ?? "";
      if (!rawBase || !adminToken)
        return json(500, { error: "UAZAPI_URL/UAZAPI_ADMIN_TOKEN ausentes" });
      apiUrl = rawBase.replace(/\/+$/, "");

      // UAZAPI 2.6 documents POST /instance/create; older servers expose
      // /instance/init. Try the historical path first and fall back on 404/405.
      const createUazapi = (path: string) =>
        fetchWithTimeout(
          `${apiUrl}${path}`,
          {
            method: "POST",
            headers: { admintoken: adminToken!, "Content-Type": "application/json" },
            body: JSON.stringify({ name: instanceName }),
          },
          30_000,
        );
      let res = await createUazapi("/instance/init");
      if (res.status === 404 || res.status === 405) res = await createUazapi("/instance/create");
      const raw = await res.text();
      console.log(
        JSON.stringify({
          event: "device_instance_created",
          provider: "uazapi",
          status: res.status,
        }),
      );
      let data: any = {};
      try {
        data = raw ? JSON.parse(raw) : {};
      } catch {
        data = { raw };
      }
      if (!res.ok) {
        const hint = /exist|duplic|já/i.test(raw)
          ? "Já existe uma instância com esse nome. Tente outro nome."
          : undefined;
        return json(res.status, {
          error: `Falha ao criar instância na Uazapi (${res.status})`,
          hint,
        });
      }
      instanceToken = data?.token ?? data?.instance?.token ?? data?.hash ?? null;
      if (!instanceToken)
        return json(502, {
          error: "Uazapi não retornou token da instância",
        });
    } else {
      const rawBase = Deno.env.get("EVOLUTION_URL") ?? "";
      const globalKey = Deno.env.get("EVOLUTION_API_KEY") ?? "";
      if (!rawBase || !globalKey)
        return json(500, { error: "EVOLUTION_URL/EVOLUTION_API_KEY ausentes" });
      apiUrl = rawBase.replace(/\/+$/, "");

      const candidatePaths = [
        "/instance/create",
        "/manager/instance/create",
        "/api/instance/create",
      ];
      let ok = false;
      let raw = "";
      let data: any = {};
      let lastStatus = 0;
      for (const path of candidatePaths) {
        const url = `${apiUrl}${path}`;
        const res = await fetchWithTimeout(
          url,
          {
            method: "POST",
            headers: { apikey: globalKey, "Content-Type": "application/json" },
            body: JSON.stringify({ instanceName, integration: "WHATSAPP-BAILEYS", qrcode: true }),
          },
          30_000,
        );
        raw = await res.text();
        lastStatus = res.status;
        console.log(
          JSON.stringify({
            event: "device_instance_created",
            provider: "evolution",
            path,
            status: res.status,
          }),
        );
        if (res.ok) {
          try {
            data = raw ? JSON.parse(raw) : {};
          } catch {
            data = { raw };
          }
          ok = true;
          break;
        }
        if (res.status === 401 || res.status === 403) break;
      }
      if (!ok) {
        const hint = /exist|duplic|já/i.test(raw)
          ? "Já existe uma instância com esse nome. Tente outro nome."
          : undefined;
        return json(lastStatus || 502, {
          error: `Falha ao criar instância na Evolution (${lastStatus})`,
          hint,
        });
      }
      apiToken =
        data?.hash?.apikey ??
        data?.hash ??
        data?.instance?.apikey ??
        data?.apikey ??
        data?.token ??
        null;
      if (typeof apiToken !== "string") apiToken = apiToken ? String(apiToken) : null;
      if (!apiToken)
        return json(502, {
          error: "Evolution não retornou apikey da instância",
        });
      qrCode = qrFromEvolution(data);
    }

    const { data: device, error: insertError } = await admin
      .from("devices")
      .insert({
        user_id: user.id,
        name: displayName,
        provider,
        instance_name: instanceName,
        status: "connecting",
        qr_code: qrCode,
      })
      .select(
        "id, name, provider, instance_name, status, phone_number, qr_code, pair_code, created_at",
      )
      .single();

    if (insertError) return json(500, { error: insertError.message });

    const { error: credentialError } = await admin.rpc("upsert_device_credentials_for_service", {
      p_device_id: device.id,
      p_api_url: apiUrl,
      p_api_token: provider === "evolution" ? apiToken : null,
      p_admin_token: provider === "uazapi" ? adminToken : null,
      p_instance_token: provider === "uazapi" ? instanceToken : null,
    });
    if (credentialError) {
      await admin.from("devices").delete().eq("id", device.id);
      return json(500, { error: "Falha ao proteger as credenciais do dispositivo" });
    }

    if (empresaId) {
      const { error: assignmentError } = await admin.from("device_empresa_assignments").insert({
        device_id: device.id,
        empresa_id: empresaId,
        assigned_by: user.id,
      });
      if (assignmentError) {
        await admin.from("devices").delete().eq("id", device.id);
        return json(500, {
          error: "Não foi possível vincular o dispositivo à empresa selecionada.",
        });
      }
    }

    return json(200, {
      device: {
        id: device.id,
        name: device.name,
        provider: device.provider,
        instance_name: device.instance_name,
        status: device.status,
        phone_number: device.phone_number,
        qr_code: device.qr_code,
        pair_code: device.pair_code,
        created_at: device.created_at,
      },
      qr_code: qrCode,
    });
  } catch (err) {
    logEvent("device_create_instance_failed", {
      error_type: err instanceof Error ? err.name : typeof err,
    });
    return json(500, { error: "Falha interna ao criar o dispositivo" });
  }
});

import {
  createServiceClient,
  createUserClient,
  errorResponse,
  fetchWithTimeout,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  z,
} from "../_shared/request-security.ts";

async function requireDirectEvaDeviceUser(request: Request): Promise<{ id: string }> {
  const client = createUserClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) {
    throw new HttpError(401, "unauthorized", "Autenticação inválida.");
  }

  const service = createServiceClient();
  const { data: activeProfile, error: profileError } = await service
    .from("profiles")
    .select("id")
    .eq("active", true)
    .or(`id.eq.${data.user.id},central_user_id.eq.${data.user.id}`)
    .limit(1)
    .maybeSingle();
  if (profileError) {
    throw new HttpError(
      503,
      "profile_authorization_unavailable",
      "Não foi possível validar o perfil ativo agora.",
    );
  }
  if (!activeProfile) {
    throw new HttpError(
      403,
      "profile_inactive",
      "Seu acesso à EVA está inativo. Solicite a reativação no Portal Yatta.",
    );
  }
  return { id: data.user.id };
}

async function requireEmpresaMembership(request: Request, empresaId: string): Promise<void> {
  const client = createUserClient(request);
  const { data, error } = await client.rpc("eva_my_operations");
  if (error) {
    throw new HttpError(
      503,
      "operation_authorization_unavailable",
      "Não foi possível validar a operação selecionada.",
    );
  }

  const allowed = Array.isArray(data) && data.some((row) => row?.empresa_id === empresaId);
  if (!allowed) {
    throw new HttpError(403, "forbidden", "Operação não autorizada para esta empresa.");
  }
}

// Revisão de segurança 25/10, item 7: registrar uma instância existente pede
// gestão da empresa (admin da empresa ou org.manage), checada como o chamador.
// O Super Admin é o único que traz para a Eva uma instância que ela não criou.
async function requireDeviceRegisterAccess(
  request: Request,
  empresaId: string,
): Promise<{ superAdmin: boolean }> {
  const client = createUserClient(request);
  const { data, error } = await client.rpc("eva_device_register_allowed", {
    p_empresa_id: empresaId,
  });
  if (error) {
    throw new HttpError(
      503,
      "device_register_authorization_unavailable",
      "Não foi possível validar a permissão para conectar dispositivos.",
    );
  }
  const access = (data ?? {}) as { allowed?: unknown; super_admin?: unknown };
  if (access.allowed !== true) {
    throw new HttpError(
      403,
      "device_register_forbidden",
      "Só o administrador da empresa pode conectar uma instância existente.",
    );
  }
  return { superAdmin: access.super_admin === true };
}

const schema = z.object({
  empresa_id: z.string().uuid(),
  provider: z.enum(["evolution", "uazapi"]),
  name: z.string().trim().min(1).max(120),
  instance_name: z.string().trim().min(1).max(120),
});

const DEVICE_SELECT =
  "id, user_id, name, provider, instance_name, phone_number, status, qr_code, pair_code, last_connected_at, created_at";
const INSTANCE_NAME_KEYS = ["name", "instanceName", "instance", "id", "Name"];

function findToken(value: unknown): string | null {
  if (!value || typeof value !== "object") return null;
  const object = value as Record<string, unknown>;
  for (const key of ["token", "apikey", "apiKey", "instanceToken", "apiToken"]) {
    if (typeof object[key] === "string" && object[key]) return object[key] as string;
  }
  for (const nested of Object.values(object)) {
    if (nested && typeof nested === "object") {
      const token = findToken(nested);
      if (token) return token;
    }
  }
  return null;
}

function findTokenForInstance(value: unknown, instanceName: string): string | null {
  const expectedName = instanceName.trim().toLocaleLowerCase();
  if (Array.isArray(value)) {
    for (const item of value) {
      const token = findTokenForInstance(item, instanceName);
      if (token) return token;
    }
    return null;
  }
  if (!value || typeof value !== "object") return null;

  const object = value as Record<string, unknown>;
  const foundName = INSTANCE_NAME_KEYS.map((key) => object[key]).find(
    (candidate) => typeof candidate === "string" && candidate.trim(),
  );
  if (typeof foundName === "string" && foundName.trim().toLocaleLowerCase() === expectedName) {
    return findToken(object);
  }

  for (const nested of Object.values(object)) {
    const token = findTokenForInstance(nested, instanceName);
    if (token) return token;
  }
  return null;
}

async function resolveUazapiToken(
  baseUrl: string,
  adminToken: string,
  instanceName: string,
): Promise<string> {
  for (const path of [
    `/instance/${encodeURIComponent(instanceName)}`,
    `/instance?instance=${encodeURIComponent(instanceName)}`,
    `/instance/info?instance=${encodeURIComponent(instanceName)}`,
  ]) {
    const response = await fetchWithTimeout(
      `${baseUrl}${path}`,
      { headers: { admintoken: adminToken } },
      10_000,
    );
    if (!response.ok) continue;
    const token = findToken(await response.json().catch(() => null));
    if (token) return token;
  }
  for (const path of ["/instance/all", "/instance/list", "/instances", "/admin/instances"]) {
    const response = await fetchWithTimeout(
      `${baseUrl}${path}`,
      { headers: { admintoken: adminToken } },
      10_000,
    );
    if (!response.ok) continue;
    const token = findTokenForInstance(await response.json().catch(() => null), instanceName);
    if (token) return token;
  }
  throw new HttpError(
    422,
    "instance_token_unavailable",
    "A instância selecionada não forneceu uma credencial de conexão.",
  );
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireDirectEvaDeviceUser(request);
    const input = await readValidatedJson(request, schema);
    await requireEmpresaMembership(request, input.empresa_id);
    const access = await requireDeviceRegisterAccess(request, input.empresa_id);
    const supabase = createServiceClient();
    const storedInstanceName = input.instance_name.trim().toLowerCase();
    const { data: matchingDevices, error: matchingDevicesError } = await supabase
      .from("devices")
      .select(DEVICE_SELECT)
      .eq("provider", input.provider)
      // eq, never ilike: a pattern such as "%" would match another instance.
      // The table stores lower(btrim(instance_name)) (trigger), so the lookup
      // must use that same form; otherwise "Chip4160" misses the saved
      // "chip4160", the insert hits the unique index and answers 500.
      .eq("instance_name", storedInstanceName)
      .limit(2);
    if (matchingDevicesError) {
      throw new HttpError(
        500,
        "device_lookup_failed",
        "Não foi possível validar a instância selecionada.",
      );
    }
    if ((matchingDevices?.length ?? 0) > 1) {
      throw new HttpError(
        409,
        "duplicate_instance_records",
        "Há registros duplicados para esta instância. Corrija-os antes de conectar.",
      );
    }

    const existingDevice = matchingDevices?.[0] ?? null;
    // Only an instance created by the Eva (it has a device record) can be
    // connected here; the shared provider account also holds other companies'
    // instances, and the admin token would hand over their credential.
    if (!existingDevice && !access.superAdmin) {
      throw new HttpError(
        403,
        "instance_not_created_by_eva",
        "Só é possível conectar uma instância criada pela Eva. Use Nova instância.",
      );
    }
    if (existingDevice && existingDevice.user_id !== user.id) {
      throw new HttpError(
        409,
        "instance_already_registered",
        "Esta instância já está vinculada a outra conta.",
      );
    }

    let existingAssignment: { empresa_id: string } | null = null;
    if (existingDevice) {
      const { data, error } = await supabase
        .from("device_empresa_assignments")
        .select("empresa_id")
        .eq("device_id", existingDevice.id)
        .is("released_at", null)
        .maybeSingle();
      if (error) {
        throw new HttpError(
          500,
          "device_assignment_lookup_failed",
          "Não foi possível validar o escopo da empresa para este dispositivo.",
        );
      }
      existingAssignment = data;
      if (existingAssignment && existingAssignment.empresa_id !== input.empresa_id) {
        throw new HttpError(
          409,
          "device_assigned_to_another_empresa",
          "Esta instância já está vinculada a outra empresa.",
        );
      }
    }

    const baseUrl = (
      input.provider === "evolution" ? Deno.env.get("EVOLUTION_URL") : Deno.env.get("UAZAPI_URL")
    )?.replace(/\/+$/, "");
    if (!baseUrl) {
      throw new HttpError(
        500,
        "provider_configuration_missing",
        "A configuração do provedor não está disponível.",
      );
    }
    const apiToken = input.provider === "evolution" ? Deno.env.get("EVOLUTION_API_KEY") : null;
    const adminToken = input.provider === "uazapi" ? Deno.env.get("UAZAPI_ADMIN_TOKEN") : null;
    if (
      (input.provider === "evolution" && !apiToken) ||
      (input.provider === "uazapi" && !adminToken)
    ) {
      throw new HttpError(
        500,
        "provider_configuration_missing",
        "A configuração do provedor não está disponível.",
      );
    }

    let existingInstanceToken: string | null = null;
    if (existingDevice && input.provider === "uazapi") {
      try {
        existingInstanceToken = (await getDeviceCredentials(supabase, existingDevice.id))
          .instance_token;
      } catch (error) {
        if (!(error instanceof HttpError) || error.code !== "missing_credentials") throw error;
      }
    }
    const instanceToken =
      input.provider === "uazapi"
        ? (existingInstanceToken ??
          (existingDevice
            ? null
            : await resolveUazapiToken(baseUrl, adminToken!, input.instance_name)))
        : null;

    const { data, error } = existingDevice
      ? await supabase
          .from("devices")
          .update({ name: input.name })
          .eq("id", existingDevice.id)
          .eq("user_id", user.id)
          .select(DEVICE_SELECT)
          .single()
      : await supabase
          .from("devices")
          .insert({
            user_id: user.id,
            name: input.name,
            provider: input.provider,
            instance_name: storedInstanceName,
          })
          .select(DEVICE_SELECT)
          .single();
    if (error || !data) {
      throw new HttpError(
        500,
        "device_persistence_failed",
        "Não foi possível salvar o dispositivo.",
      );
    }

    let createdAssignment = false;
    if (!existingAssignment) {
      const { error: assignmentError } = await supabase.from("device_empresa_assignments").insert({
        device_id: data.id,
        empresa_id: input.empresa_id,
        assigned_by: user.id,
      });
      if (assignmentError) {
        if (!existingDevice) await supabase.from("devices").delete().eq("id", data.id);
        throw new HttpError(
          500,
          "device_assignment_persistence_failed",
          "Não foi possível vincular o dispositivo à empresa selecionada.",
        );
      }
      createdAssignment = true;
    }

    const { error: credentialError } = await supabase.rpc("upsert_device_credentials_for_service", {
      p_device_id: data.id,
      p_api_url: baseUrl,
      p_api_token: apiToken,
      p_admin_token: adminToken,
      p_instance_token: instanceToken,
    });
    if (credentialError) {
      if (!existingDevice) await supabase.from("devices").delete().eq("id", data.id);
      if (existingDevice && createdAssignment) {
        await supabase
          .from("device_empresa_assignments")
          .delete()
          .eq("device_id", data.id)
          .eq("empresa_id", input.empresa_id)
          .is("released_at", null);
      }
      throw new HttpError(
        500,
        "credential_persistence_failed",
        "Não foi possível proteger a credencial do dispositivo.",
      );
    }
    logEvent("device_registered", {
      user_id: user.id,
      provider: input.provider,
      device_id: data.id,
      existing: Boolean(existingDevice),
    });
    return jsonResponse(request, existingDevice ? 200 : 201, {
      device: data,
      existing: Boolean(existingDevice),
    });
  } catch (error) {
    logEvent("device_registration_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});

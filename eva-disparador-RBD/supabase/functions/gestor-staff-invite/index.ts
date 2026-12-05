// Acessos da equipe: listar, convidar, trocar papel, desligar e religar.
//
// POST { action, tenantSlug, ... } com o JWT do usuário (verify_jwt = true).
//
// Toda decisão de permissão fica no banco: os comandos SECURITY DEFINER
// (202610170023 e 202610180050) são chamados com o JWT do usuário e exigem
// admin.full na empresa. O service_role só entra depois que o banco gravou o
// convite, para mandar o e-mail do Supabase Auth.
//
// O convite (command_invite_staff) fica PENDENTE até a própria pessoa aceitar:
// - conta nova ou não confirmada: e-mail de convite; ao confirmar pelo link,
//   o gatilho da 0023 consome o convite e ela cria a senha;
// - conta já confirmada (o Auth responde email_exists): e-mail com link de
//   entrada para /definir-senha?modo=aceitar, onde ela aceita o convite.
// Nos dois casos o administrador recebe a mesma resposta e a pessoa só aparece
// na lista depois de aceitar, então a tela não revela se a conta existia.
// Erros saem genéricos e em português.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { corsHeaders, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import {
  acceptRedirectUrl,
  buildRpcCall,
  emailField,
  inviteResult,
  isExistingUserError,
  isStaffAction,
  mapDatabaseError,
  optionalText,
  resolveRedirectUrl,
  StaffAccessError,
  tenantSlugField,
  type RpcCall,
} from "./logic.ts";

type Client = ReturnType<typeof authenticatedClient>;

async function userClient(request: Request): Promise<Client> {
  let client: Client;
  try {
    client = authenticatedClient(request);
  } catch {
    throw new StaffAccessError("Sessão inválida. Entre de novo.", 401);
  }
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw new StaffAccessError("Sessão inválida. Entre de novo.", 401);
  return client;
}

async function rpc(client: Client, call: RpcCall): Promise<unknown> {
  const { data, error } = await client.rpc(call.functionName, { input: call.input });
  if (error) throw mapDatabaseError(error);
  return data;
}

async function sendInviteEmail(email: string, fullName: string, redirectTo: string, id: string) {
  const service = serviceClient();
  const invite = await service.auth.admin.inviteUserByEmail(email, {
    redirectTo,
    data: fullName ? { full_name: fullName } : undefined,
  });
  if (!invite.error) return;

  if (isExistingUserError(invite.error)) {
    // Conta já confirmada (o GoTrue só responde email_exists nesse caso). O
    // convite acabou de ser gravado PENDENTE pelo banco; o link de entrada leva
    // à tela de aceite. Nada de vínculo sem o clique da pessoa.
    const signIn = await service.auth.signInWithOtp({
      email,
      options: { shouldCreateUser: false, emailRedirectTo: acceptRedirectUrl(redirectTo) },
    });
    if (!signIn.error) return;
    console.error(`[staff-invite] ${id} accept link email failed: ${signIn.error.status ?? ""}`);
  } else {
    console.error(`[staff-invite] ${id} invite email failed: ${invite.error.status ?? ""}`);
  }
  throw new StaffAccessError(
    "Convite registrado, mas o e-mail não pôde ser enviado agora. Tente reenviar em alguns minutos.",
    502,
  );
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS")
    return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") {
    return jsonResponse(
      { error: { code: "REQUEST_ERROR", message: "Método não permitido.", requestId: id } },
      405,
    );
  }

  try {
    const contentLength = Number(request.headers.get("content-length") ?? "0");
    if (contentLength > 8_192) throw new StaffAccessError("Requisição muito grande.", 413);

    const parsed: unknown = await request.json().catch(() => null);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new StaffAccessError("Requisição inválida.", 422);
    }
    const body = parsed as Record<string, unknown>;
    if (!isStaffAction(body.action)) throw new StaffAccessError("Ação inválida.", 422);
    const action = body.action;
    const tenantSlug = tenantSlugField(body);
    const client = await userClient(request);

    if (action === "invite") {
      // Sem endereço configurado não grava convite que não poderia ser enviado.
      const redirectTo = resolveRedirectUrl(Deno.env.get("GESTOR_STAFF_INVITE_REDIRECT_URL"));
      const email = emailField(body);
      const fullName = optionalText(body, "fullName", 120);
      const created = (await rpc(client, buildRpcCall(action, body, tenantSlug))) as {
        roleCode?: string;
      } | null;
      await sendInviteEmail(email, fullName, redirectTo, id);
      const result = inviteResult(email, String(created?.roleCode ?? ""));
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "revoke-invitation") {
      // O comando de 0023 confere a permissão na empresa dona do convite; aqui
      // também se exige que o convite seja da empresa da tela.
      const call = buildRpcCall(action, body, tenantSlug);
      const listing = (await rpc(client, buildRpcCall("list", body, tenantSlug))) as {
        invitations?: Array<{ invitationId?: string }>;
      } | null;
      const belongs = (listing?.invitations ?? []).some(
        (invitation) => String(invitation.invitationId).toLowerCase() === call.input.invitationId,
      );
      if (!belongs) throw new StaffAccessError("Registro não encontrado nesta empresa.", 404);
      const result = await rpc(client, call);
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    const result = await rpc(client, buildRpcCall(action, body, tenantSlug));
    return jsonResponse({ ok: true, result, requestId: id }, 200);
  } catch (error) {
    const known = error instanceof StaffAccessError ? error : null;
    if (!known) console.error(`[staff-invite] ${id} unexpected error`);
    const status = known?.status ?? 500;
    return jsonResponse(
      {
        error: {
          code: status >= 500 ? "INTERNAL_ERROR" : "REQUEST_ERROR",
          message: known?.message ?? "Não foi possível concluir a operação. Tente de novo.",
          requestId: id,
        },
      },
      status,
    );
  }
});

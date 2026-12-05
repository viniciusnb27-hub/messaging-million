import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import {
  corsHeaders as buildCorsHeaders,
  errorResponse,
  handlePreflight,
  logEvent,
  requireUser,
} from "../_shared/request-security.ts";
import {
  FRANCHISE_INVITE_ACTION,
  FRANCHISE_SUBMITTED_MESSAGE,
  franchiseInviteCreatedNow,
  franchiseCallerIsUnitSupervisor,
  franchiseInviteDecision,
  franchiseInviteRedirect,
  franchiseInviteReferenceMs,
  franchiseRpcRefusal,
  parseFranchiseInvite,
} from "./franchise-invite.ts";

type ManagedRole =
  | "admin"
  | "seller"
  | "supervisor"
  | "c_level"
  | "sales_manager"
  | "franchise_manager";

const managedRoles: ManagedRole[] = [
  "admin",
  "seller",
  "supervisor",
  "c_level",
  "sales_manager",
  "franchise_manager",
];

// Roles a company manager (org.manage, not Super Admin) may hand out.
const companyManagedRoles: ManagedRole[] = [
  "seller",
  "supervisor",
  "sales_manager",
  "franchise_manager",
];

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const serviceClientFor = (url: string, serviceKey: string) =>
  createClient(url, serviceKey, { auth: { persistSession: false } });
type AdminClient = ReturnType<typeof serviceClientFor>;

// One provisioning path for every new login (Diretoria in Usuários and the
// franchise supervisor): profile, global role, identity and the company
// membership. Any failure removes the auth user again.
async function provisionUser(
  admin: AdminClient,
  input: {
    userId: string;
    name: string;
    email: string;
    cpfDigits: string | null;
    phoneDigits: string | null;
    role: ManagedRole;
    empresaId: string;
  },
) {
  const { userId, name, email, cpfDigits, phoneDigits, role, empresaId } = input;
  const { error: profileError } = await admin
    .from("profiles")
    .upsert({ id: userId, name, email, active: true });
  const { error: roleError } = await admin.from("user_roles").insert({ user_id: userId, role });
  const { error: identityError } = await admin.from("eva_identity_profiles").insert({
    user_id: userId,
    display_name: name,
    email,
    phone: phoneDigits,
    cpf_digits: cpfDigits,
    login_name: cpfDigits ?? email,
    eva_role: role,
    status: "active",
    identity_source: "supabase",
  });
  // The new user belongs to the selected company, so the CRM, teams and
  // seller pickers of that company see them.
  const { error: memberError } = empresaId
    ? await admin
        .from("crm_empresa_members")
        .upsert({ empresa_id: empresaId, user_id: userId, role, active: true })
    : { error: null };
  if (profileError || roleError || identityError || memberError) {
    await admin.auth.admin.deleteUser(userId);
    throw profileError ?? roleError ?? identityError ?? memberError;
  }
}

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  try {
    const authorization = req.headers.get("Authorization");
    if (!authorization) return json({ error: "Não autenticado" }, 401);

    const url = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url || !anonKey || !serviceKey) throw new Error("Configuração do servidor incompleta");

    const callerClient = createClient(url, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false },
    });
    // The shared checks also refuse an inactive profile (a deactivated admin
    // keeps a valid token until it expires), a missing portal session and a
    // patient session.
    let caller: Awaited<ReturnType<typeof requireUser>>;
    try {
      caller = await requireUser(req);
    } catch (error) {
      return errorResponse(req, error);
    }

    const { data: callerRoles } = await callerClient
      .from("user_roles")
      .select("role")
      .eq("user_id", caller.id);
    const isSuperAdmin = Boolean(callerRoles?.some((item) => item.role === "admin"));
    const body = await req.json().catch(() => ({}));
    const action = body.action ?? "create";
    const empresaId =
      typeof body.empresaId === "string" && uuidPattern.test(body.empresaId) ? body.empresaId : "";

    // F50-U: the franchise supervisor invites a seller for the own unit. Not
    // gated by org.manage: the database decides through
    // eva_franquia_supervisor_convite_preparar (service_role, with the caller
    // id checked first via eva_franquia_meu_acesso) and, as the caller,
    // _vendedor_vincular (flag
    // eva.franquia_supervisor_cadastra_vendedor, active supervisor of that
    // unit, seller-only target in the same company). The role is always
    // seller and there is no password: the person gets the Supabase Auth
    // invite and sets it on /reset-password (first access).
    if (action === FRANCHISE_INVITE_ACTION) {
      const input = parseFranchiseInvite(body);
      if (!input.ok) return json({ error: input.error }, input.status);
      const invite = input.value;
      // F52-S: the preparar answers 'criar' vs 'indisponivel', so it is
      // service_role only (the supervisor cannot probe e-mails calling the
      // database directly). First check here, as the caller, that the caller is
      // the supervisor of this unit; the database checks the same id again.
      const { data: access, error: accessError } = await callerClient.rpc(
        "eva_franquia_meu_acesso",
        { p_empresa_id: invite.empresaId },
      );
      if (accessError || !franchiseCallerIsUnitSupervisor(access, invite.businessUnitId)) {
        const refused = franchiseRpcRefusal(accessError ?? { message: "franquia_sem_acesso" });
        return json({ error: refused.error }, refused.status);
      }
      const service = serviceClientFor(url, serviceKey);
      const { data: plan, error: planError } = await service.rpc(
        "eva_franquia_supervisor_convite_preparar",
        {
          p_empresa_id: invite.empresaId,
          p_business_unit_id: invite.businessUnitId,
          p_email: invite.email,
          p_actor_user_id: caller.id,
        },
      );
      if (planError) {
        const refused = franchiseRpcRefusal(planError);
        return json({ error: refused.error }, refused.status);
      }
      const decision = franchiseInviteDecision(plan);
      // A new e-mail and an unavailable one get the SAME answer: the supervisor
      // never learns whether the e-mail exists in the EVA.
      const submitted = () => json({ status: "submitted", message: FRANCHISE_SUBMITTED_MESSAGE });
      if (decision.kind === "neutral") return submitted();
      if (decision.kind === "already") {
        return json({ status: decision.kind, message: decision.message });
      }
      const linkToTeam = (userId: string, isNew: boolean) =>
        callerClient.rpc("eva_franquia_supervisor_vendedor_vincular", {
          p_empresa_id: invite.empresaId,
          p_business_unit_id: invite.businessUnitId,
          p_user_id: userId,
          p_tipo_contrato: invite.contractType,
          p_novo: isNew,
        });
      if (decision.kind === "link") {
        const { error: linkError } = await linkToTeam(decision.userId, false);
        if (linkError) {
          const refused = franchiseRpcRefusal(linkError);
          return json({ error: refused.error }, refused.status);
        }
        logEvent("franchise_seller_linked", { business_unit_id: invite.businessUnitId });
        return json({ status: "linked", userId: decision.userId });
      }
      const redirectTo = franchiseInviteRedirect(
        (corsHeaders as Record<string, string>)["Access-Control-Allow-Origin"],
      );
      if (!redirectTo) return json({ error: "Convite indisponível nesta origem." }, 503);
      // Reference time from the database clock (now() in the preparar), not the
      // edge clock: a skewed edge clock cannot make an old account look new.
      const requestStartedAt = franchiseInviteReferenceMs(plan);
      if (requestStartedAt === null) {
        return json({ error: "Não foi possível cadastrar agora. Tente de novo." }, 503);
      }
      logEvent("franchise_seller_invite_clock", {
        business_unit_id: invite.businessUnitId,
        clock_skew_ms: Date.now() - requestStartedAt,
      });
      const { data: invited, error: inviteError } = await service.auth.admin.inviteUserByEmail(
        invite.email,
        { redirectTo, data: { full_name: invite.name } },
      );
      if (inviteError || !invited?.user) return submitted();
      // For an existing unconfirmed account the invite returns THAT account:
      // never provision (overwrite profile/role) nor delete it.
      if (!franchiseInviteCreatedNow(invited.user, requestStartedAt)) {
        logEvent("franchise_seller_invite_existing_account", {
          business_unit_id: invite.businessUnitId,
        });
        return submitted();
      }
      const newUserId = invited.user.id;
      await provisionUser(service, {
        userId: newUserId,
        name: invite.name,
        email: invite.email,
        cpfDigits: null,
        phoneDigits: invite.phoneDigits,
        role: "seller",
        empresaId: invite.empresaId,
      });
      const { error: linkError } = await linkToTeam(newUserId, true);
      if (linkError) {
        await service.auth.admin.deleteUser(newUserId);
        const refused = franchiseRpcRefusal(linkError);
        return json({ error: refused.error }, refused.status);
      }
      logEvent("franchise_seller_invited", { business_unit_id: invite.businessUnitId });
      return submitted();
    }

    // GES-01: without the Super Admin role, the caller manages only the users
    // of one company, and only with org.manage there (checked as the caller;
    // the service role would always pass). Super Admin keeps the global view.
    if (!isSuperAdmin) {
      if (!empresaId) {
        return json({ error: "Selecione a empresa para gerenciar os usuários" }, 403);
      }
      const { data: allowed, error: allowedError } = await callerClient.rpc(
        "eva_company_users_manage_allowed",
        { p_empresa_id: empresaId },
      );
      if (allowedError || allowed !== true) {
        return json({ error: "Você não tem permissão para gerenciar usuários desta empresa" }, 403);
      }
    }

    const admin = serviceClientFor(url, serviceKey);
    const companyScoped = !isSuperAdmin;
    const companyMemberIds = async () => {
      const { data, error } = await admin
        .from("crm_empresa_members")
        .select("user_id")
        .eq("empresa_id", empresaId)
        .eq("active", true);
      if (error) throw error;
      return (data ?? []).map((item) => item.user_id as string);
    };
    // Every membership of the company, active or not, so a manager still sees
    // (and can reactivate) someone deactivated in this company.
    const companyMemberships = async () => {
      const { data, error } = await admin
        .from("crm_empresa_members")
        .select("user_id, role, active")
        .eq("empresa_id", empresaId);
      if (error) throw error;
      return (data ?? []) as { user_id: string; role: string; active: boolean }[];
    };
    const assignableRoles = companyScoped ? companyManagedRoles : managedRoles;

    if (action === "list" && companyScoped) {
      // A company manager sees the role and status in this company, never the
      // global account state or the global roles.
      const memberships = await companyMemberships();
      if (memberships.length === 0) return json({ users: [] });
      const { data: profiles, error: profilesError } = await admin
        .from("profiles")
        .select("id, name, email, active, created_at")
        .in(
          "id",
          memberships.map((item) => item.user_id),
        )
        .order("created_at", { ascending: false });
      if (profilesError) throw profilesError;
      const membershipByUser = new Map(memberships.map((item) => [item.user_id, item]));
      return json({
        users: (profiles ?? []).map((profile) => {
          const membership = membershipByUser.get(profile.id);
          return {
            ...profile,
            active: Boolean(profile.active && membership?.active),
            roles: membership ? [membership.role] : [],
          };
        }),
      });
    }

    if (action === "list") {
      const memberIds = companyScoped ? await companyMemberIds() : null;
      if (memberIds && memberIds.length === 0) return json({ users: [] });
      const profilesQuery = admin
        .from("profiles")
        .select("id, name, email, active, created_at")
        .order("created_at", { ascending: false });
      const rolesQuery = admin.from("user_roles").select("user_id, role");
      const [{ data: profiles, error: profilesError }, { data: roles, error: rolesError }] =
        await Promise.all([
          memberIds ? profilesQuery.in("id", memberIds) : profilesQuery,
          memberIds ? rolesQuery.in("user_id", memberIds) : rolesQuery,
        ]);
      if (profilesError) throw profilesError;
      if (rolesError) throw rolesError;
      const rolesByUser = new Map<string, string[]>();
      for (const item of roles ?? []) {
        rolesByUser.set(item.user_id, [...(rolesByUser.get(item.user_id) ?? []), item.role]);
      }
      return json({
        users: (profiles ?? []).map((profile) => ({
          ...profile,
          roles: rolesByUser.get(profile.id) ?? [],
        })),
      });
    }

    if (action === "create") {
      const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
      const password = typeof body.password === "string" ? body.password : "";
      const name = typeof body.name === "string" ? body.name.trim() : "";
      const cpfDigits = typeof body.cpf === "string" ? body.cpf.replace(/\D/g, "") : "";
      const role = body.role as ManagedRole;
      if (
        !email ||
        password.length < 12 ||
        !name ||
        !/^\d{11}$/.test(cpfDigits) ||
        !assignableRoles.includes(role)
      ) {
        return json(
          {
            error:
              "Informe nome, email, CPF, senha temporária (mínimo 12 caracteres) e papel válido",
          },
          400,
        );
      }

      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: { full_name: name },
      });
      if (createError || !created.user)
        return json({ error: createError?.message ?? "Falha ao criar usuário" }, 400);

      const userId = created.user.id;
      await provisionUser(admin, {
        userId,
        name,
        email,
        cpfDigits,
        phoneDigits: null,
        role,
        empresaId,
      });
      return json(
        { user: { id: userId, name, email, cpf: cpfDigits, active: true, roles: [role] } },
        201,
      );
    }

    if (action === "list-sellers") {
      const { data: sellerRoles, error: rolesError } = await admin
        .from("user_roles")
        .select("user_id")
        .eq("role", "seller");
      if (rolesError) throw rolesError;
      const memberIds = companyScoped ? new Set(await companyMemberIds()) : null;
      const ids = (sellerRoles ?? [])
        .map((item) => item.user_id)
        .filter((id) => !memberIds || memberIds.has(id));
      if (ids.length === 0) return json({ sellers: [] });
      const { data: sellerProfiles, error: profilesError } = await admin
        .from("profiles")
        .select("id, name, email, active")
        .in("id", ids)
        .order("name");
      if (profilesError) throw profilesError;
      return json({ sellers: sellerProfiles ?? [] });
    }

    const userId = typeof body.userId === "string" ? body.userId : "";
    if (!userId) return json({ error: "Usuário inválido" }, 400);
    if (userId === caller.id && action === "set-active" && body.active === false) {
      return json({ error: "Você não pode desativar a própria conta" }, 400);
    }
    if (companyScoped) {
      // A company manager changes only members of that company, never their
      // own account, a Super Admin or a Diretoria account.
      if (userId === caller.id) {
        return json({ error: "Você não pode alterar o próprio acesso" }, 403);
      }
      if (!(await companyMemberships()).some((item) => item.user_id === userId)) {
        return json({ error: "Usuário não pertence a esta empresa" }, 403);
      }
      // Someone who also works for another company is managed by the Super
      // Admin: a manager here must not change what they do elsewhere.
      const { data: otherMemberships, error: otherMembershipsError } = await admin
        .from("crm_empresa_members")
        .select("empresa_id")
        .eq("user_id", userId)
        .eq("active", true)
        .neq("empresa_id", empresaId)
        .limit(1);
      if (otherMembershipsError) throw otherMembershipsError;
      if ((otherMemberships ?? []).length > 0) {
        return json(
          { error: "Este usuário também atua em outra empresa. Peça a alteração ao Super Admin." },
          403,
        );
      }
      const { data: targetRoles, error: targetRolesError } = await admin
        .from("user_roles")
        .select("role")
        .eq("user_id", userId);
      if (targetRolesError) throw targetRolesError;
      if (targetRoles?.some((item) => item.role === "admin" || item.role === "c_level")) {
        return json({ error: "Somente o Super Admin altera contas da Diretoria" }, 403);
      }
    }

    if (action === "set-active" && companyScoped) {
      // Company scope: only the membership in this company changes. Banning
      // the login and the global profile stay with the Super Admin.
      const active = body.active === true;
      const { error: memberError } = await admin
        .from("crm_empresa_members")
        .update({ active })
        .eq("empresa_id", empresaId)
        .eq("user_id", userId);
      if (memberError) throw memberError;
      return json({ ok: true });
    }

    if (action === "set-role" && companyScoped) {
      // Company scope: the role is the role in this company. user_roles is
      // global and stays with the Super Admin.
      const role = body.role as ManagedRole;
      if (!assignableRoles.includes(role)) return json({ error: "Papel inválido" }, 400);
      const { error: memberError } = await admin
        .from("crm_empresa_members")
        .update({ role })
        .eq("empresa_id", empresaId)
        .eq("user_id", userId);
      if (memberError) throw memberError;
      return json({ ok: true });
    }

    if (action === "set-active") {
      const active = body.active === true;
      const { error: profileError } = await admin
        .from("profiles")
        .update({ active })
        .eq("id", userId);
      if (profileError) throw profileError;
      const { error: identityError } = await admin
        .from("eva_identity_profiles")
        .update({ status: active ? "active" : "suspended" })
        .eq("user_id", userId);
      if (identityError) throw identityError;
      const { error: userError } = await admin.auth.admin.updateUserById(userId, {
        ban_duration: active ? "none" : "876000h",
      });
      if (userError) throw userError;
      return json({ ok: true });
    }

    if (action === "set-role") {
      const role = body.role as ManagedRole;
      if (!assignableRoles.includes(role)) return json({ error: "Papel inválido" }, 400);
      if (userId === caller.id && role !== "admin")
        return json({ error: "Você não pode remover seu próprio acesso de Super Admin" }, 400);
      const { error: deleteError } = await admin
        .from("user_roles")
        .delete()
        .eq("user_id", userId)
        .in("role", managedRoles);
      if (deleteError) throw deleteError;
      const { error: insertError } = await admin
        .from("user_roles")
        .insert({ user_id: userId, role });
      if (insertError) throw insertError;
      const { error: identityError } = await admin
        .from("eva_identity_profiles")
        .update({ eva_role: role })
        .eq("user_id", userId);
      if (identityError) throw identityError;
      if (empresaId) {
        const { error: memberError } = await admin
          .from("crm_empresa_members")
          .update({ role })
          .eq("empresa_id", empresaId)
          .eq("user_id", userId);
        if (memberError) throw memberError;
      }
      return json({ ok: true });
    }

    return json({ error: "Ação inválida" }, 400);
  } catch (error) {
    logEvent("admin_create_user_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return json({ error: "Erro interno" }, 500);
  }
});

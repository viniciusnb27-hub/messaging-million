import { readFile, mkdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { createClient } from "@supabase/supabase-js";
import { parseTenantConfig } from "@yatta/tenant-config";
import { loadChargeTermsDefaults, withChargeTermsDefaults } from "./business-rules.js";
import { createProvisionPlan } from "./plan.js";
import { isPlaceholderAdminEmail, isTestAdminEmail, PROVISION_RPC } from "./provision-rpc.js";
import { resolveWorkspacePath } from "./workspace-paths.js";

function argument(name: string): string | undefined {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

const command = process.argv[2] ?? "validate";
const configPath = resolveWorkspacePath(
  argument("--config") ?? process.env.TENANT_CONFIG_PATH ?? "tenants/luto-cruzeiro.json",
);
const raw = JSON.parse(await readFile(configPath, "utf8")) as unknown;
const parsedConfig = parseTenantConfig(raw);
// Padrões sugeridos de juros e taxas (business-rules.json do tenant), se houver.
const config = withChargeTermsDefaults(
  parsedConfig,
  await loadChargeTermsDefaults(parsedConfig.slug),
);
const plan = createProvisionPlan(config);
const generatedDir = resolveWorkspacePath(".generated");
await mkdir(generatedDir, { recursive: true });

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function responseErrorMessage(response: unknown): string | undefined {
  if (!isRecord(response) || !isRecord(response.error)) return undefined;
  return typeof response.error.message === "string" ? response.error.message : undefined;
}

function responseData(response: unknown): unknown {
  return isRecord(response) ? response.data : undefined;
}

function activeTenant(response: unknown): { id: string; slug: string } | undefined {
  const data = responseData(response);
  if (!isRecord(data) || data.status !== "ACTIVE") return undefined;
  const id = typeof data.id === "string" ? data.id : undefined;
  const slug = typeof data.slug === "string" ? data.slug : undefined;
  return id && slug ? { id, slug } : undefined;
}

async function writeGenerated() {
  await writeFile(
    path.join(generatedDir, `provision-plan-${config.slug}.json`),
    JSON.stringify(plan, null, 2) + "\n",
  );
  await writeFile(
    path.join(generatedDir, `tenant-runtime-${config.slug}.json`),
    JSON.stringify(config, null, 2) + "\n",
  );
  await mkdir(resolveWorkspacePath("apps/web/src/config"), { recursive: true });
  await writeFile(
    resolveWorkspacePath("apps/web/src/config/tenant.generated.json"),
    JSON.stringify(config, null, 2) + "\n",
  );
}

if (command === "validate") {
  await writeGenerated();
  console.log(`Tenant válido: ${config.slug}`);
  console.log(`Módulos resolvidos: ${plan.modules.join(", ")}`);
  process.exit(0);
}

if (command === "plan") {
  await writeGenerated();
  console.log(JSON.stringify(plan, null, 2));
  process.exit(0);
}

const url = process.env.SUPABASE_URL;
const serviceRole = process.env.SUPABASE_SERVICE_ROLE_KEY;
const dryRun = process.env.PROVISION_DRY_RUN !== "false";

if (command === "provision") {
  await writeGenerated();
  if (dryRun) {
    console.log(
      `Dry-run concluído para ${config.slug}. Defina PROVISION_DRY_RUN=false para aplicar.`,
    );
    process.exit(0);
  }
  if (!url || !serviceRole) {
    throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");
  }

  // No banco da EVA as tabelas e os comandos do GestorFlow ficam no schema gestor.
  const client = createClient(url, serviceRole, {
    db: { schema: "gestor" },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  // A função interna da provisão fica em gestor_private, que a API não mostra. A
  // porta pública é gestor.command_provision_tenant, só service_role.
  const provisionResponse: unknown = await client.rpc(PROVISION_RPC, {
    input_config: config,
  });
  if (responseErrorMessage(provisionResponse)) {
    throw new Error(responseErrorMessage(provisionResponse));
  }

  if (config.initialAdmin) {
    const placeholderAdmin = isPlaceholderAdminEmail(config.initialAdmin.email);
    if (placeholderAdmin) {
      console.warn(`Convite administrativo ignorado para ${config.slug}: e-mail pendente.`);
    } else {
      // Vínculo e papel vêm só do convite gravado pelo backend (service_role)
      // em gestor.organization_invitations (202610170023). O user_metadata do
      // convite do Auth leva apenas o nome; tenant_slug/requested_role ali
      // seriam editáveis pelo próprio usuário e não concedem mais nada.
      const invitationResponse: unknown = await client.rpc(
        "command_create_organization_invitation",
        {
          input: {
            tenantSlug: config.slug,
            email: config.initialAdmin.email,
            roleCode: "OWNER",
            expiresInDays: 7,
          },
        },
      );
      if (responseErrorMessage(invitationResponse)) {
        throw new Error(responseErrorMessage(invitationResponse));
      }
      const invitation = responseData(invitationResponse);
      const alreadyMember = isRecord(invitation) && invitation.accepted === true;

      if (!alreadyMember && isTestAdminEmail(config.initialAdmin.email)) {
        // Administrador de teste (tenants/*.test.json): fica como convite
        // pendente no banco, sem e-mail do Auth nem usuário criado.
        console.warn(
          `Convite pendente gravado para ${config.initialAdmin.email} (e-mail de teste): ` +
            "nenhum e-mail foi enviado e nenhum usuário foi criado no Auth.",
        );
      } else if (!alreadyMember) {
        const { error: inviteError } = await client.auth.admin.inviteUserByEmail(
          config.initialAdmin.email,
          { data: { full_name: config.initialAdmin.fullName } },
        );
        if (inviteError && !inviteError.message.toLowerCase().includes("already")) {
          throw inviteError;
        }
        if (inviteError) {
          console.warn(
            `Usuário ${config.initialAdmin.email} já existe sem e-mail confirmado: ` +
              "o papel OWNER será concedido quando ele confirmar o e-mail (convite válido por 7 dias).",
          );
        }
      }
    }
  }

  console.log(JSON.stringify(responseData(provisionResponse), null, 2));
  process.exit(0);
}

if (command === "smoke") {
  if (!url || !serviceRole) {
    if (dryRun) {
      await writeGenerated();
      console.log(`Smoke local: configuração e plano válidos para ${config.slug}.`);
      process.exit(0);
    }
    throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");
  }
  const client = createClient(url, serviceRole, {
    db: { schema: "gestor" },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const smokeResponse: unknown = await client
    .from("platform_tenants")
    .select("id, organization_id, slug, status, config, provisioned_at")
    .eq("slug", config.slug)
    .single();
  const tenant = activeTenant(smokeResponse);
  if (!tenant) {
    throw new Error(responseErrorMessage(smokeResponse) ?? "Tenant smoke test failed.");
  }
  console.log(JSON.stringify({ ok: true, tenant: tenant.slug, tenantId: tenant.id }, null, 2));
  process.exit(0);
}

throw new Error(`Unknown command: ${command}`);

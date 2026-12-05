import { pathToFileURL } from "node:url";

const CONFIRMATION = "RECREATE_EVA_RUNTIME_SAME_SHA";
export const disabledScopes = [
  "apply_migrations",
  "preview_migrations",
  "deploy_edge_functions",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_aiqfome_catalog_canary",
  "activate_patient_registration",
];

function validate(packet, releaseSha, generation) {
  const keys = [
    "releaseSha",
    "generation",
    "confirmation",
    "actorUserId",
    "authorizationReference",
    "reason",
    "scope",
  ];
  if (
    !packet ||
    Array.isArray(packet) ||
    Object.keys(packet).length !== keys.length ||
    Object.keys(packet).some((key) => !keys.includes(key))
  )
    throw new Error("runtime_recreate_packet_invalid");
  if (
    !/^[a-f0-9]{40}$/.test(releaseSha ?? "") ||
    packet.releaseSha !== releaseSha ||
    !/^r[1-9][0-9]{0,19}-[1-9][0-9]{0,5}$/.test(generation ?? "") ||
    packet.generation !== generation ||
    packet.confirmation !== CONFIRMATION
  )
    throw new Error("runtime_recreate_binding_invalid");
  if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(packet.actorUserId ?? ""))
    throw new Error("runtime_recreate_actor_required");
  for (const key of ["authorizationReference", "reason"]) {
    if (
      typeof packet[key] !== "string" ||
      packet[key].trim().length < 8 ||
      packet[key].length > 300 ||
      /[\x00-\x1f\x7f]/.test(packet[key])
    )
      throw new Error("runtime_recreate_authority_required");
  }
  const scope = packet.scope;
  if (
    !scope ||
    Array.isArray(scope) ||
    Object.keys(scope).length !== disabledScopes.length + 2 ||
    scope.deploy_application !== true ||
    scope.edge_manifest !== "pr156_full" ||
    disabledScopes.some((name) => scope[name] !== false)
  )
    throw new Error("runtime_recreate_app_only_required");
  return packet;
}

export function prepareRuntimeRecreate(env) {
  if (env.RUNTIME_RECREATE !== "true") throw new Error("runtime_recreate_explicit_mode_required");
  const spec = JSON.parse(env.RUNTIME_RECREATE_SPEC ?? "null");
  if (
    !spec ||
    Array.isArray(spec) ||
    Object.keys(spec).length !== 3 ||
    Object.keys(spec).some(
      (name) => !["actorUserId", "authorizationReference", "reason"].includes(name),
    )
  )
    throw new Error("runtime_recreate_spec_invalid");
  // Generation can only come from Actions' run identity, never the operator JSON.
  const generation = `r${env.GITHUB_RUN_ID}-${env.GITHUB_RUN_ATTEMPT}`;
  const scope = {
    deploy_application: env.DEPLOY_APPLICATION === "true",
    edge_manifest: env.EDGE_MANIFEST,
  };
  for (const name of disabledScopes) {
    if (env[name.toUpperCase()] !== "false") throw new Error("runtime_recreate_app_only_required");
    scope[name] = false;
  }
  return validate(
    {
      releaseSha: env.RELEASE_SHA,
      generation,
      confirmation: env.RUNTIME_RECREATE_CONFIRMATION,
      ...spec,
      scope,
    },
    env.RELEASE_SHA,
    generation,
  );
}

export function verifyRuntimeRecreate(encoded, releaseSha, generation) {
  if (
    typeof encoded !== "string" ||
    encoded.length > 4096 ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(encoded)
  )
    throw new Error("runtime_recreate_encoding_invalid");
  const decoded = Buffer.from(encoded, "base64");
  if (decoded.toString("base64") !== encoded) throw new Error("runtime_recreate_encoding_invalid");
  return validate(JSON.parse(decoded.toString("utf8")), releaseSha, generation);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    if (process.argv[2] === "prepare") {
      const packet = prepareRuntimeRecreate(process.env);
      console.log("EVA_RUNTIME_RECREATE=true");
      console.log(`EVA_RUNTIME_GENERATION=${packet.generation}`);
      console.log(
        `EVA_RUNTIME_RECREATE_PACKET=${Buffer.from(JSON.stringify(packet)).toString("base64")}`,
      );
    } else if (process.argv[2] === "verify") {
      console.log(
        JSON.stringify(
          verifyRuntimeRecreate(
            process.env.EVA_RUNTIME_RECREATE_PACKET,
            process.argv[3],
            process.argv[4],
          ),
        ),
      );
    } else throw new Error("runtime_recreate_command_invalid");
  } catch {
    console.error("Runtime recreation authorization is invalid; no deployment is authorized.");
    process.exitCode = 1;
  }
}

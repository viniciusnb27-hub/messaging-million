#!/usr/bin/env node
// Recalcula o resumo (hash) do CPF das pessoas antigas e guarda a cópia
// cifrada (frente L17, migration 202610190020_luto_cpf_pepper).
//
// Antes da L17 o cadastro manual gravava people.cpf_hash = sha256(cpf), sem o
// segredo (pepper), e sem cópia cifrada. A segunda via procura
// sha256("<pepper>:identifier:<cpf>"), então essas famílias não eram
// encontradas. Este script troca o resumo pelo resumo com segredo e grava a
// cópia cifrada, no mesmo formato de supabase/functions/_shared/person-cpf.ts.
//
// De onde vem o CPF de cada pessoa:
//   1. da cópia cifrada que a pessoa já tem (encrypted_private_data); ou
//   2. de uma lista de CPFs (--cpfs arquivo), porque o resumo antigo não deixa
//      voltar ao CPF. O script calcula o resumo antigo de cada CPF da lista e
//      acha a pessoa. Quem não estiver na lista fica como PENDENTE_CPF.
//
// Por padrão só SIMULA (não grava nada). Para gravar, use --aplicar.
// Nada é apagado: a linha antiga da segunda via fica INACTIVE.
// O CPF nunca é impresso; a saída traz só o id da pessoa e a situação.
//
// Uso:
//   SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... DATA_ENCRYPTION_KEY=... \
//   PUBLIC_PAYMENT_SECURITY_PEPPER=... \
//   node scripts/luto-recalcular-resumo-cpf.mjs --org <uuid> [--cpfs lista.csv] [--aplicar]
//
// As variáveis são as mesmas das Edge Functions (sem o pepper, usa a
// DATA_ENCRYPTION_KEY, igual a elas). Rode com os valores do ambiente certo:
// resumo calculado com outro pepper não é encontrado pela segunda via.
// Módulos do Node só na linha de comando: o teste das Edge Functions importa
// este arquivo no Deno, que não tem @types/node no CI.
const nodeModule = (name) => import(name);

const encoder = new TextEncoder();

function bytesToBase64(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

function base64ToBytes(value) {
  return Uint8Array.from(atob(value), (character) => character.charCodeAt(0));
}

export async function sha256Hex(value) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(value));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function aesKey(secret) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(secret));
  return crypto.subtle.importKey("raw", digest, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
}

// Mesmo formato de supabase/functions/_shared/crypto.ts (encryptJson/decryptJson).
export async function encryptJson(value, secret) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv },
    await aesKey(secret),
    encoder.encode(JSON.stringify(value)),
  );
  return `v1.${bytesToBase64(iv)}.${bytesToBase64(new Uint8Array(data))}`;
}

export async function decryptJson(ciphertext, secret) {
  const [version, iv, data] = String(ciphertext).split(".");
  if (version !== "v1" || !iv || !data) throw new Error("Cópia cifrada em formato desconhecido.");
  const plaintext = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: base64ToBytes(iv) },
    await aesKey(secret),
    base64ToBytes(data),
  );
  return JSON.parse(new TextDecoder().decode(plaintext));
}

export function validCpf(value) {
  const cpf = String(value).replace(/\D/g, "");
  if (cpf.length !== 11 || /^(.)\1{10}$/.test(cpf)) return false;
  const check = (length) => {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += Number(cpf[i]) * (length + 1 - i);
    const result = sum % 11 < 2 ? 0 : 11 - (sum % 11);
    return result === Number(cpf[length]);
  };
  return check(9) && check(10);
}

/** CPFs válidos de um CSV/TXT: qualquer campo com 11 dígitos (com ou sem pontuação). */
export function cpfsFromText(text) {
  const found = new Set();
  for (const field of String(text).split(/[\n\r;,\t]+/)) {
    const digits = field.replace(/\D/g, "");
    if (digits.length === 11 && validCpf(digits)) found.add(digits);
  }
  return [...found];
}

export function secretsFrom(env) {
  const encryptionKey = env.DATA_ENCRYPTION_KEY;
  if (!encryptionKey) throw new Error("DATA_ENCRYPTION_KEY não configurada.");
  return { encryptionKey, pepper: env.PUBLIC_PAYMENT_SECURITY_PEPPER || encryptionKey };
}

export const pepperedCpfHash = (cpf, pepper) => sha256Hex(`${pepper}:identifier:${cpf}`);

/**
 * Decide o que fazer com cada pessoa. Não grava nada.
 * candidates: linhas de public.people_cpf_rehash_candidates
 *   ({ person_id, cpf_hash, cpf_last4, cpf_ciphertext }).
 * Situações: OK, ATUALIZAR, PENDENTE_CPF, ERRO_CIFRA.
 *
 * @param {{
 *   candidates: Array<{ person_id: string; cpf_hash: string; cpf_last4?: string | null; cpf_ciphertext?: string | null }>;
 *   cpfs?: string[];
 *   secrets: { encryptionKey: string; pepper: string };
 * }} input
 * @returns {Promise<Array<{ personId: string; expectedHash: string; status: string; newHash?: string; newCiphertext?: string | null }>>}
 */
export async function planRehash({ candidates, cpfs = [], secrets }) {
  const byHash = new Map();
  for (const cpf of cpfs) {
    byHash.set(await sha256Hex(cpf), cpf);
    byHash.set(await pepperedCpfHash(cpf, secrets.pepper), cpf);
  }
  const plan = [];
  for (const row of candidates) {
    const item = { personId: row.person_id, expectedHash: row.cpf_hash };
    let cpf;
    if (row.cpf_ciphertext) {
      try {
        const decoded = await decryptJson(row.cpf_ciphertext, secrets.encryptionKey);
        cpf = String(decoded.identifier ?? "").replace(/\D/g, "");
      } catch {
        cpf = undefined;
      }
      if (!cpf || !validCpf(cpf)) {
        plan.push({ ...item, status: "ERRO_CIFRA" });
        continue;
      }
    } else {
      cpf = byHash.get(row.cpf_hash);
    }
    if (!cpf || (row.cpf_last4 && cpf.slice(-4) !== row.cpf_last4)) {
      plan.push({ ...item, status: "PENDENTE_CPF" });
      continue;
    }
    const newHash = await pepperedCpfHash(cpf, secrets.pepper);
    const newCiphertext = row.cpf_ciphertext
      ? null
      : await encryptJson({ identifier: cpf, identifierType: "CPF" }, secrets.encryptionKey);
    if (newHash === row.cpf_hash && !newCiphertext) {
      plan.push({ ...item, status: "OK" });
      continue;
    }
    plan.push({ ...item, status: "ATUALIZAR", newHash, newCiphertext });
  }
  return plan;
}

function postgrestRpc(env) {
  const url = env.SUPABASE_URL;
  const key = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) throw new Error("SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY são obrigatórias.");
  return async (name, args) => {
    const response = await fetch(`${url.replace(/\/$/, "")}/rest/v1/rpc/${name}`, {
      method: "POST",
      // No banco da EVA os comandos do GestorFlow ficam no schema gestor.
      headers: {
        apikey: key,
        authorization: `Bearer ${key}`,
        "content-type": "application/json",
        "accept-profile": "gestor",
        "content-profile": "gestor",
      },
      body: JSON.stringify(args),
    });
    if (!response.ok) throw new Error(`${name} falhou (HTTP ${response.status}).`);
    return response.json();
  };
}

/**
 * Executa o plano. rpc(name, args) chama as funções do banco como service_role.
 *
 * @param {{
 *   rpc: (name: string, args: Record<string, unknown>) => Promise<any>;
 *   organizationId: string;
 *   cpfs: string[];
 *   secrets: { encryptionKey: string; pepper: string };
 *   apply: boolean;
 *   requestId: string;
 * }} input
 * @returns {Promise<Array<{ personId: string; status: string }>>}
 */
export async function runRehash({ rpc, organizationId, cpfs, secrets, apply, requestId }) {
  const candidates = await rpc("people_cpf_rehash_candidates", {
    target_organization_id: organizationId,
    request_id: requestId,
  });
  const plan = await planRehash({ candidates, cpfs, secrets });
  const results = [];
  for (const item of plan) {
    if (item.status !== "ATUALIZAR" || !apply) {
      results.push({ personId: item.personId, status: item.status });
      continue;
    }
    const outcome = await rpc("people_cpf_rehash_apply", {
      target_organization_id: organizationId,
      target_person_id: item.personId,
      expected_cpf_hash: item.expectedHash,
      new_cpf_hash: item.newHash,
      new_cpf_ciphertext: item.newCiphertext,
      request_id: requestId,
    });
    results.push({ personId: item.personId, status: String(outcome?.status ?? "DESCONHECIDO") });
  }
  if (apply && results.some((result) => result.status === "UPDATED")) {
    await rpc("rebuild_payment_portal_subjects", { target_organization_id: organizationId });
  }
  return results;
}

function argValue(args, name) {
  const index = args.indexOf(name);
  return index >= 0 ? args[index + 1] : undefined;
}

async function main() {
  const args = process.argv.slice(2);
  const organizationId = argValue(args, "--org");
  if (!organizationId || !/^[0-9a-f-]{36}$/i.test(organizationId)) {
    console.error("Informe --org <uuid da empresa>.");
    process.exit(2);
  }
  const apply = args.includes("--aplicar");
  const cpfFile = argValue(args, "--cpfs");
  const cpfs = cpfFile
    ? cpfsFromText(await (await nodeModule("node:fs/promises")).readFile(cpfFile, "utf8"))
    : [];
  const requestId = `luto-recalcular-resumo-cpf:${new Date().toISOString()}`;
  const results = await runRehash({
    rpc: postgrestRpc(process.env),
    organizationId,
    cpfs,
    secrets: secretsFrom(process.env),
    apply,
    requestId,
  });
  const counts = {};
  for (const result of results) {
    counts[result.status] = (counts[result.status] ?? 0) + 1;
    if (result.status !== "OK") console.log(`${result.personId}\t${result.status}`);
  }
  console.log(apply ? "Modo: APLICAR (gravado)" : "Modo: SIMULAÇÃO (nada gravado; use --aplicar)");
  console.log(`CPFs lidos da lista: ${cpfs.length}`);
  console.log(JSON.stringify(counts));
  console.log(`request id da auditoria: ${requestId}`);
}

const scriptArg =
  typeof process !== "undefined" && Array.isArray(process.argv) ? process.argv[1] : "";
const isMain =
  Boolean(scriptArg) &&
  decodeURIComponent(import.meta.url)
    .replace(/\\/g, "/")
    .endsWith(
      String(scriptArg)
        .replace(/\\/g, "/")
        .replace(/^[A-Za-z]:/, ""),
    );
if (isMain) {
  main().catch((error) => {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
  });
}

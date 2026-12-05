const SHA_PATTERN = /^[0-9a-f]{40}$/i;

export type ReleaseIdentity = {
  buildSha: string | null;
  runtimeSha: string | null;
};

export function normalizeReleaseSha(value: string | null | undefined): string | null {
  const normalized = value?.trim().toLowerCase() ?? "";
  return SHA_PATTERN.test(normalized) ? normalized : null;
}

export function releaseIdentityStatus(identity: ReleaseIdentity) {
  if (!identity.buildSha || !identity.runtimeSha) return "unverified" as const;
  return identity.buildSha === identity.runtimeSha ? ("verified" as const) : ("mismatch" as const);
}

export const buildReleaseSha = normalizeReleaseSha(import.meta.env.VITE_EVA_RELEASE_SHA);

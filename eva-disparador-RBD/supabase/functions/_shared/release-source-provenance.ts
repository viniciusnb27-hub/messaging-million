const IMMUTABLE_GIT_SHA_RE = /^[a-f0-9]{40}$/;
export const EVA_RELEASE_SOURCE_SHA_ENV = "EVA_RELEASE_SHA";

/** The deployment supplies the immutable release SHA; runtime never manufactures one. */
export function resolveReleaseSourceSha(value: string | null | undefined): string | null {
  const sourceSha = typeof value === "string" ? value.trim() : "";
  return IMMUTABLE_GIT_SHA_RE.test(sourceSha) ? sourceSha : null;
}

export function resolveRuntimeReleaseSourceSha(): string | null {
  return resolveReleaseSourceSha(Deno.env.get(EVA_RELEASE_SOURCE_SHA_ENV));
}

import type { PlatformModule } from "@yatta/tenant-config";
import { resolveModules } from "@yatta/tenant-config";

export function resolveRuntimeModules(
  requestedModules: readonly PlatformModule[],
  status: { loading: boolean; error?: string },
): PlatformModule[] {
  if (status.loading || status.error) return [];
  return resolveModules(requestedModules);
}

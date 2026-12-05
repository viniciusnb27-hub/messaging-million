import type { ChatModelMode, ChatRoute, ChatRoutingGates } from "./contracts";

// Pure policy only. Networking, secrets, persistence, and customer effects
// belong to the future server-side gateway after latest-main reconciliation.
export function selectChatRoute(mode: ChatModelMode, gates: ChatRoutingGates = {}): ChatRoute {
  const localAllowed = gates.localNodeHealthy === true && gates.localTenantAuthorized === true;
  const remoteAllowed = gates.remoteProviderHealthy !== false;

  if (!remoteAllowed && !localAllowed) {
    return { primary: null, shadow: null, fallback: null, reason: "no_healthy_provider" };
  }

  if (mode === "local" && localAllowed) {
    return {
      primary: "local",
      shadow: null,
      fallback: remoteAllowed ? "remote" : null,
      reason: "local_tenant_authorized",
    };
  }

  if (mode === "shadow" && localAllowed && remoteAllowed) {
    return {
      primary: "remote",
      shadow: "local",
      fallback: null,
      reason: "shadow_comparison_only",
    };
  }

  if (remoteAllowed) {
    return { primary: "remote", shadow: null, fallback: null, reason: "remote_default" };
  }

  return {
    primary: "local",
    shadow: null,
    fallback: null,
    reason: "remote_unavailable_local_authorized",
  };
}

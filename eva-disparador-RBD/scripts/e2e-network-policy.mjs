const LOOPBACK = "127.0.0.1";
const RESERVED_PORTS = new Set([54321, 54331, 54332]);

export function createE2ENetworkPolicy(appPort) {
  if (
    !Number.isSafeInteger(appPort) ||
    appPort < 1 ||
    appPort > 65_535 ||
    RESERVED_PORTS.has(appPort)
  ) {
    throw new TypeError("E2E_APP_PORT_INVALID");
  }

  return Object.freeze({
    appOrigin: `http://${LOOPBACK}:${appPort}`,
    supabaseOrigin: `http://${LOOPBACK}:54331`,
    permits(input) {
      let url;
      try {
        url = input instanceof URL ? input : new URL(String(input));
      } catch {
        return false;
      }
      if (url.protocol !== "http:" || url.username || url.password) return false;
      if (url.hostname !== LOOPBACK) return false;
      return url.origin === this.appOrigin || url.origin === this.supabaseOrigin;
    },
  });
}

export function assertE2ENetworkDestination(input, policy) {
  if (!policy?.permits(input)) {
    let destination = "<invalid URL>";
    try {
      destination = String(input instanceof URL ? input : new URL(String(input)).origin);
    } catch {
      // Keep the diagnostic inert; never resolve hostnames here.
    }
    throw new Error(`E2E_NETWORK_DESTINATION_BLOCKED: ${destination}`);
  }
}

import { spawnSync } from "node:child_process";

if (process.platform !== "linux") {
  console.error("E2E network isolation requires Linux network namespaces (unshare --net).");
  process.exit(126);
}

const appPort = process.env.EVA_E2E_PORT ?? "3101";
if (
  !/^\d{1,5}$/.test(appPort) ||
  Number(appPort) < 1 ||
  Number(appPort) > 65_535 ||
  [54321, 54331, 54332].includes(Number(appPort))
) {
  console.error(
    "EVA_E2E_PORT must be a fixed TCP port from 1 through 65535 under network isolation.",
  );
  process.exit(2);
}

const firewallSetup = `
  set -eu
  ip link set lo up
  iptables -w -P INPUT DROP
  iptables -w -P FORWARD DROP
  iptables -w -P OUTPUT DROP
  iptables -w -A INPUT -i lo -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -w -A OUTPUT -o lo -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -w -A INPUT -i lo -p tcp -m multiport --dports ${appPort},54331 -j ACCEPT
  iptables -w -A OUTPUT -o lo -p tcp -m multiport --dports ${appPort},54331 -j ACCEPT
  ip6tables -w -P INPUT DROP
  ip6tables -w -P FORWARD DROP
  ip6tables -w -P OUTPUT DROP
  ip6tables -w -A INPUT -i lo -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ip6tables -w -A OUTPUT -o lo -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ip6tables -w -A INPUT -i lo -p tcp -m multiport --dports ${appPort},54331 -j ACCEPT
  ip6tables -w -A OUTPUT -o lo -p tcp -m multiport --dports ${appPort},54331 -j ACCEPT
`;

const probe = spawnSync("unshare", ["--net", "--", "sh", "-c", firewallSetup], {
  stdio: "ignore",
  env: { PATH: process.env.PATH ?? "/usr/bin:/bin" },
});
if (probe.error || probe.status !== 0) {
  console.error(
    "E2E network isolation unavailable. Run on Linux with unshare --net, iproute2, iptables, ip6tables and permission to configure a network namespace, or in a container/VM with equivalent default-deny IPv4/IPv6 rules allowing only TCP loopback to the app port and 127.0.0.1:54331.",
  );
  process.exit(126);
}

const executable = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const command = spawnSync(
  "unshare",
  [
    "--net",
    "--",
    "sh",
    "-c",
    `${firewallSetup}\nexec "$@"`,
    "e2e-isolated",
    executable,
    "exec",
    "playwright",
    "test",
    // Optional spec paths and flags, e.g. `bun run test:e2e tests/e2e/x.spec.ts
    // --project=desktop-chromium`; still executed inside the namespace.
    ...process.argv.slice(2),
  ],
  {
    stdio: "inherit",
    env: {
      ...process.env,
      PLAYWRIGHT_E2E_BUILD: "1",
      EVA_E2E_NETWORK_ISOLATED: "1",
    },
    shell: false,
  },
);
if (command.error) throw command.error;
if (command.signal) process.kill(process.pid, command.signal);
else process.exit(command.status ?? 1);

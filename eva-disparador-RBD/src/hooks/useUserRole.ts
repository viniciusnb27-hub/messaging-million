import { useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuthStore } from "@/stores/authStore";

export type AppRole =
  | "admin"
  | "moderator"
  | "user"
  | "client"
  | "seller"
  | "supervisor"
  | "c_level"
  | "sales_manager"
  | "franchise_manager";

const ROLE_LOOKUP_TIMEOUT_MS = 8_000;

type QueryOutcome<T> = { status: "success"; value: T } | { status: "error" | "timeout" };
type RoleQueryResponse = { data?: Array<{ role: string }> | null; error?: unknown | null };
type ProfileQueryResponse = { data?: { active: boolean } | null; error?: unknown | null };
type ClientDeviceAccessResponse = {
  data?: Array<{ device_id: string }> | null;
  error?: unknown | null;
};

function resolveWithin<T>(request: PromiseLike<T>): Promise<QueryOutcome<T>> {
  return new Promise((resolve) => {
    const timeout = window.setTimeout(() => resolve({ status: "timeout" }), ROLE_LOOKUP_TIMEOUT_MS);

    Promise.resolve(request).then(
      (result) => {
        window.clearTimeout(timeout);
        resolve({ status: "success", value: result });
      },
      () => {
        window.clearTimeout(timeout);
        resolve({ status: "error" });
      },
    );
  });
}

function resolveAppRole(roles: Array<{ role: string }>): AppRole {
  return (roles.find((x) => x.role === "c_level")?.role ??
    roles.find((x) => x.role === "admin")?.role ??
    roles.find((x) => x.role === "sales_manager")?.role ??
    roles.find((x) => x.role === "franchise_manager")?.role ??
    roles.find((x) => x.role === "client")?.role ??
    roles.find((x) => x.role === "supervisor")?.role ??
    roles.find((x) => x.role === "seller")?.role ??
    roles.find((x) => x.role === "moderator")?.role ??
    "user") as AppRole;
}

export function resolveAuthorizationState(
  roleQuery: RoleQueryResponse | null,
  profileQuery: ProfileQueryResponse | null,
) {
  const role =
    roleQuery && !roleQuery.error
      ? resolveAppRole((roleQuery.data ?? []) as Array<{ role: string }>)
      : null;
  const active = Boolean(role) && !profileQuery?.error && profileQuery?.data?.active === true;

  return { role, active };
}

type ResolvedAuthorization = {
  role: AppRole | null;
  roles: AppRole[];
  allowedDeviceIds: string[];
  active: boolean;
};

const KNOWN_ROLES: readonly string[] = [
  "admin",
  "moderator",
  "user",
  "client",
  "seller",
  "supervisor",
  "c_level",
  "sales_manager",
  "franchise_manager",
];

/**
 * The shell, the sidebar, the route guard and most pages ask for the role at
 * the same time. One lookup per user is shared by every hook instance and kept
 * briefly, instead of each instance querying user_roles and profiles on mount.
 */
const AUTHORIZATION_CACHE_TTL_MS = 60_000;
const authorizationCache = new Map<
  string,
  { promise: Promise<ResolvedAuthorization>; resolvedAt: number | null; failed: boolean }
>();

async function fetchAuthorization(userId: string): Promise<ResolvedAuthorization> {
  const [rolesResponse, profileResponse] = await Promise.all([
    resolveWithin(supabase.from("user_roles").select("role").eq("user_id", userId)),
    resolveWithin(supabase.from("profiles").select("active").eq("id", userId).maybeSingle()),
  ]);

  const roleQuery = rolesResponse.status === "success" ? rolesResponse.value : null;
  const profileQuery = profileResponse.status === "success" ? profileResponse.value : null;
  const { role, active } = resolveAuthorizationState(roleQuery, profileQuery);
  const roles = ((roleQuery?.data ?? []) as Array<{ role: string }>)
    .map((entry) => entry.role)
    .filter((entry): entry is AppRole => KNOWN_ROLES.includes(entry));

  let allowedDeviceIds: string[] = [];
  if (role === "client") {
    const accessResponse = await resolveWithin(
      supabase.from("client_device_access").select("device_id").eq("user_id", userId),
    );
    if (
      accessResponse.status === "success" &&
      !(accessResponse.value as ClientDeviceAccessResponse).error
    ) {
      const access = (accessResponse.value as ClientDeviceAccessResponse).data;
      allowedDeviceIds = (access ?? []).map((entry) => entry.device_id);
    }
  }

  return { role, roles, allowedDeviceIds, active };
}

function loadAuthorization(userId: string): Promise<ResolvedAuthorization> {
  const cached = authorizationCache.get(userId);
  if (
    cached &&
    !cached.failed &&
    (cached.resolvedAt === null || Date.now() - cached.resolvedAt < AUTHORIZATION_CACHE_TTL_MS)
  ) {
    return cached.promise;
  }
  const entry = {
    promise: fetchAuthorization(userId).then((resolved) => {
      entry.resolvedAt = Date.now();
      // A lookup that found no role (timeout or RLS hiccup) is not kept, so the
      // next mount retries instead of locking the person out for a minute.
      entry.failed = resolved.role === null;
      return resolved;
    }),
    resolvedAt: null as number | null,
    failed: false,
  };
  authorizationCache.set(userId, entry);
  return entry.promise;
}

/** Test and sign-out helper: forgets every cached authorization lookup. */
export function resetUserRoleCache() {
  authorizationCache.clear();
}

export function useUserRole() {
  const user = useAuthStore((s) => s.user);
  const userId = user?.id;
  const [role, setRole] = useState<AppRole | null>(null);
  const [roles, setRoles] = useState<AppRole[]>([]);
  const [allowedDeviceIds, setAllowedDeviceIds] = useState<string[]>([]);
  const [active, setActive] = useState(false);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    if (!userId) {
      setRole(null);
      setRoles([]);
      setAllowedDeviceIds([]);
      setActive(false);
      setLoading(false);
      return;
    }
    let cancelled = false;
    setRole(null);
    setRoles([]);
    setAllowedDeviceIds([]);
    setActive(false);
    setLoading(true);
    void loadAuthorization(userId).then((resolved) => {
      if (cancelled) return;
      setRole(resolved.role);
      setRoles(resolved.roles);
      setAllowedDeviceIds(resolved.allowedDeviceIds);
      setActive(resolved.active);
      setLoading(false);
    });
    return () => {
      cancelled = true;
    };
  }, [userId]);

  return {
    role,
    roles,
    active,
    allowedDeviceIds,
    loading,
    isAdmin: role === "admin",
    isClient: role === "client",
    isSeller: role === "seller",
    isSupervisor: role === "supervisor",
    isCLevel: roles.includes("c_level"),
  };
}

import type { SellerRole } from "@/lib/types";

export const academyProductId =
  process.env.CENTRAL_PRODUCT_ID || "yatta_academy";

export const academySessionCookie = "yatta_academy_session";

export type AcademyRole = SellerRole;

export type CentralUser = {
  id: string;
  email: string;
  name: string;
  role: string;
  status: "active" | "suspended" | string;
  immutable?: boolean;
  loginName?: string | null;
  mfaEnabled?: boolean;
};

export type CentralProductGrant = {
  id: string;
  name: string;
  description?: string;
  url?: string;
  icon?: string;
  accessLevel?: "read" | "write" | "admin" | string;
  modules?: Record<string, unknown>;
  constraints?: Record<string, unknown>;
};

export type CentralSession = {
  user: CentralUser;
  products: CentralProductGrant[];
  token?: string;
  expiresAt?: string;
};

export type AcademyAccess = {
  role: AcademyRole;
  canManageUsers: boolean;
  canAccessAdmin: boolean;
  isRootAdmin: boolean;
  trainingTracks: string[];
  leadAccessPolicy: string;
  grant: CentralProductGrant;
};

export type AcademySession = {
  user: CentralUser;
  access: AcademyAccess;
  token: string;
  expiresAt?: string;
};

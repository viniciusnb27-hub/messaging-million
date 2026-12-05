"use client";

import { createContext, useContext } from "react";
import type { Seller } from "@/lib/types";

type AcademySessionContextValue = {
  seller: Seller;
  gamingEnabled: boolean;
};

const SessionSellerContext = createContext<AcademySessionContextValue | null>(null);

export function SessionSellerProvider({ seller, gamingEnabled = false, children }: { seller: Seller; gamingEnabled?: boolean; children: React.ReactNode }) {
  return <SessionSellerContext.Provider value={{ seller, gamingEnabled }}>{children}</SessionSellerContext.Provider>;
}

export function useSessionSeller() {
  const session = useContext(SessionSellerContext);
  if (!session) throw new Error("SessionSellerProvider ausente.");
  return session.seller;
}

export function useAcademySession() {
  const session = useContext(SessionSellerContext);
  if (!session) throw new Error("SessionSellerProvider ausente.");
  return session;
}

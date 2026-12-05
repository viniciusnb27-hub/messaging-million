"use client";

import { useEffect, useState } from "react";
import type { AcademyBootstrap, Seller } from "@/lib/types";

function emptyData(seller: Seller): AcademyBootstrap {
  return {
    seller,
    sellers: [seller],
    trainingModules: [],
    productPrices: [],
    quizQuestions: [],
    simulationScenarios: [],
    leads: [],
    scoreHistory: [],
    scoreEvents: [],
    leaderboard: [],
    quizLearning: { attemptCount: 0, errors: [], recommendedModules: [] },
    conversations: [],
    simulationEvaluations: [],
    certification: { ready: false, requirements: [] },
    adminAuditLogs: [],
    adminOverview: {
      activeSellers: 0,
      averageScore: 0,
      complianceEvents: 0,
      certifiedSellers: 0,
      approvedSellers: 0,
      blockedSellers: 0,
      averageConversionRate: 0,
      averageResponseRate: 0,
    },
  };
}

export function useAcademyData(seller: Seller) {
  const [data, setData] = useState<AcademyBootstrap>(() => emptyData(seller));
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    let active = true;

    async function load() {
      setLoading(true);
      setError("");
      try {
        const response = await fetch("/api/app/bootstrap", { cache: "no-store" });
        const payload = await response.json().catch(() => ({}));
        if (!response.ok) {
          throw new Error(typeof payload.error === "string" ? payload.error : "Falha ao carregar dados da Academy.");
        }
        if (active) setData(payload as AcademyBootstrap);
      } catch (cause) {
        if (active) setError(cause instanceof Error ? cause.message : "Falha ao carregar dados da Academy.");
      } finally {
        if (active) setLoading(false);
      }
    }

    void load();
    return () => {
      active = false;
    };
  }, []);

  return { data, loading, error };
}

"use client";

import {
  Area,
  AreaChart,
  CartesianGrid,
  Line,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";
import type { ScoreHistoryPoint } from "@/lib/types";

export function PerformanceChart({ data }: { data?: ScoreHistoryPoint[] }) {
  const scoreHistory = data ?? [];

  if (!scoreHistory.length) {
    return (
      <div className="grid h-[320px] place-items-center rounded-[24px] border border-dashed border-white/10 bg-white/[0.025] text-center">
        <div>
          <p className="text-sm font-medium text-white">Histórico ainda vazio</p>
          <p className="mt-2 max-w-sm text-sm text-slate-400">
            Conclua quizzes, simulações ou revisões para gerar evolução real de score.
          </p>
        </div>
      </div>
    );
  }

  return (
    <div className="h-[320px] w-full">
      <ResponsiveContainer width="100%" height="100%">
        <AreaChart data={scoreHistory} margin={{ left: -18, right: 8, top: 12, bottom: 0 }}>
          <defs>
            <linearGradient id="scoreGlow" x1="0" y1="0" x2="0" y2="1">
              <stop offset="5%" stopColor="#FFB620" stopOpacity={0.35} />
              <stop offset="95%" stopColor="#FFB620" stopOpacity={0.02} />
            </linearGradient>
            <linearGradient id="infoGlow" x1="0" y1="0" x2="0" y2="1">
              <stop offset="5%" stopColor="#38BDF8" stopOpacity={0.24} />
              <stop offset="95%" stopColor="#38BDF8" stopOpacity={0.02} />
            </linearGradient>
          </defs>
          <CartesianGrid stroke="rgba(203,213,225,0.08)" vertical={false} />
          <XAxis dataKey="week" tickLine={false} axisLine={false} stroke="#94A3B8" fontSize={12} />
          <YAxis tickLine={false} axisLine={false} stroke="#94A3B8" fontSize={12} />
          <Tooltip
            cursor={{ stroke: "rgba(255,182,32,0.28)" }}
            contentStyle={{
              background: "rgba(8,16,32,0.92)",
              border: "1px solid rgba(255,255,255,0.12)",
              borderRadius: 16,
              color: "#FFFFFF",
              boxShadow: "0 18px 70px rgba(0,0,0,0.35)",
            }}
          />
          <Area type="monotone" dataKey="score" stroke="#FFB620" strokeWidth={2} fill="url(#scoreGlow)" />
          <Area type="monotone" dataKey="simulations" stroke="#38BDF8" strokeWidth={1.5} fill="url(#infoGlow)" />
          <Line type="monotone" dataKey="conversions" stroke="#22C55E" strokeWidth={1.8} dot={false} />
          <Line type="monotone" dataKey="compliance" stroke="#EF4444" strokeWidth={1.8} dot={false} />
        </AreaChart>
      </ResponsiveContainer>
    </div>
  );
}

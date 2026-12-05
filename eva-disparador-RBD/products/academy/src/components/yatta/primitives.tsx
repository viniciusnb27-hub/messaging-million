"use client";

import Link from "next/link";
import { motion, useReducedMotion } from "framer-motion";
import {
  AlertTriangle,
  ArrowRight,
  Award,
  CheckCircle2,
  ChevronRight,
  Copy,
  FileCheck2,
  Lock,
  PlayCircle,
  ShieldAlert,
  ShieldCheck,
  Sparkles,
  Target,
  TrendingUp,
  Video,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { Skeleton } from "@/components/ui/skeleton";
import { cn } from "@/lib/utils";
import type {
  ComplianceFinding,
  CrmRecord,
  EvaluationReport,
  Lead,
  LeadAccess,
  LeadLevel,
  ModuleStatus,
  ProductPrice,
  TrainingModule,
} from "@/lib/types";
import { validateCrm } from "@/lib/rules/scoring";

const toneClasses = {
  amber: "border-[#FFB620]/25 bg-[#FFB620]/10 text-[#FFCF70]",
  blue: "border-[#38BDF8]/25 bg-[#38BDF8]/10 text-[#7DD3FC]",
  green: "border-[#22C55E]/25 bg-[#22C55E]/10 text-[#86EFAC]",
  red: "border-[#EF4444]/25 bg-[#EF4444]/10 text-[#FCA5A5]",
  slate: "border-white/10 bg-white/[0.04] text-slate-200",
};

export function GlassCard({
  className,
  children,
}: {
  className?: string;
  children: React.ReactNode;
}) {
  const reduceMotion = useReducedMotion();

  return (
    <motion.section
      whileHover={reduceMotion ? undefined : { y: -2 }}
      transition={{ duration: 0.28, ease: "easeOut" }}
      className={cn("glass-panel rounded-[22px] p-4 sm:rounded-[24px] sm:p-5", className)}
    >
      {children}
    </motion.section>
  );
}

export function PageHeader({
  eyebrow,
  title,
  description,
  action,
}: {
  eyebrow?: string;
  title: string;
  description: string;
  action?: React.ReactNode;
}) {
  return (
    <div className="flex flex-col gap-3 md:flex-row md:items-end md:justify-between">
      <div className="max-w-3xl">
        {eyebrow ? (
          <p className="mb-2 text-xs font-semibold uppercase tracking-[0.18em] text-[#FFB620]">
            {eyebrow}
          </p>
        ) : null}
        <h1 className="text-balance text-[1.75rem] font-semibold leading-[1.14] text-white sm:text-4xl">{title}</h1>
        <p className="mt-3 max-w-2xl text-sm leading-6 text-slate-300">{description}</p>
      </div>
      {action ? <div className="flex w-full shrink-0 items-center gap-2 [&>*]:w-full md:w-auto md:[&>*]:w-auto">{action}</div> : null}
    </div>
  );
}

export function MetricCard({
  label,
  value,
  helper,
  icon,
  tone = "slate",
}: {
  label: string;
  value: string | number;
  helper: string;
  icon: React.ReactNode;
  tone?: keyof typeof toneClasses;
}) {
  return (
    <GlassCard className="min-h-[126px] p-4 sm:min-h-[142px]">
      <div className="flex items-start justify-between gap-3">
        <div className={cn("flex size-10 items-center justify-center rounded-2xl border", toneClasses[tone])}>
          {icon}
        </div>
        <TrendingUp className="size-4 text-slate-500" aria-hidden="true" />
      </div>
      <div className="mt-4 sm:mt-5">
        <p className="text-sm text-slate-400">{label}</p>
        <p className="mt-1 text-2xl font-semibold text-white">{value}</p>
        <p className="mt-2 text-xs leading-5 text-slate-400">{helper}</p>
      </div>
    </GlassCard>
  );
}

export function ComplianceBadge({ status }: { status: "safe" | "attention" | "failed" }) {
  if (status === "failed") {
    return (
      <Badge className="border-[#EF4444]/30 bg-[#EF4444]/12 text-[#FCA5A5]" variant="outline">
        <ShieldAlert className="size-3" /> Compliance reprovado
      </Badge>
    );
  }
  if (status === "attention") {
    return (
      <Badge className="border-[#F59E0B]/30 bg-[#F59E0B]/12 text-[#FCD34D]" variant="outline">
        <AlertTriangle className="size-3" /> Atenção
      </Badge>
    );
  }
  return (
    <Badge className="border-[#22C55E]/30 bg-[#22C55E]/12 text-[#86EFAC]" variant="outline">
      <ShieldCheck className="size-3" /> Seguro
    </Badge>
  );
}

export function ProgressRing({
  value,
  label,
}: {
  value: number;
  label: string;
}) {
  const radius = 44;
  const circumference = 2 * Math.PI * radius;
  const offset = circumference - (value / 100) * circumference;

  return (
    <div className="relative size-28" role="img" aria-label={`${label}: ${value}%`}>
      <svg className="size-28 -rotate-90" viewBox="0 0 112 112">
        <circle cx="56" cy="56" r={radius} fill="none" stroke="rgba(203,213,225,0.13)" strokeWidth="10" />
        <circle
          cx="56"
          cy="56"
          r={radius}
          fill="none"
          stroke="url(#ringGradient)"
          strokeLinecap="round"
          strokeWidth="10"
          strokeDasharray={circumference}
          strokeDashoffset={offset}
        />
        <defs>
          <linearGradient id="ringGradient" x1="0" y1="0" x2="1" y2="1">
            <stop stopColor="#FFB620" />
            <stop offset="1" stopColor="#FF8A00" />
          </linearGradient>
        </defs>
      </svg>
      <div className="absolute inset-0 flex flex-col items-center justify-center">
        <span className="text-2xl font-semibold text-white">{value}</span>
        <span className="text-[10px] uppercase text-slate-400">{label}</span>
      </div>
    </div>
  );
}

export function LevelTimeline({
  levels,
  access,
}: {
  levels: LeadLevel[];
  access: LeadAccess;
}) {
  return (
    <div className="grid gap-3 md:grid-cols-6">
      {levels.map((level) => {
        const active = level.id === access.level.id;
        const unlocked = level.id <= access.level.id && access.status !== "blocked";
        return (
          <div
            key={level.id}
            className={cn(
              "relative rounded-[18px] border p-3 transition",
              active
                ? "border-[#FFB620]/55 bg-[#FFB620]/12 shadow-[0_0_40px_rgba(255,182,32,0.12)]"
                : unlocked
                  ? "border-[#22C55E]/25 bg-[#22C55E]/8"
                  : "border-white/10 bg-white/[0.035]"
            )}
          >
            <div className="flex items-center justify-between">
              <span className="text-xs text-slate-400">Nível {level.id}</span>
              {unlocked ? <CheckCircle2 className="size-4 text-[#22C55E]" /> : <Lock className="size-4 text-slate-500" />}
            </div>
            <p className="mt-3 text-sm font-medium text-white">{level.shortTitle}</p>
            <p className="mt-1 text-xs leading-5 text-slate-400">{level.leadType}</p>
          </div>
        );
      })}
    </div>
  );
}

export function LeadAccessCard({ access }: { access: LeadAccess }) {
  return (
    <GlassCard className="p-5">
      <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
        <div>
          <div className="flex items-center gap-2">
            <Badge variant={access.status === "blocked" ? "destructive" : "outline"}>
              {access.status === "blocked" ? "Bloqueado" : access.status === "limited" ? "Limitado" : "Liberado"}
            </Badge>
            <span className="text-sm text-slate-400">{access.level.title}</span>
          </div>
          <h2 className="mt-3 text-xl font-semibold text-white">{access.typeDeLead}</h2>
          <p className="mt-2 text-sm leading-6 text-slate-300">
            {access.blockedReason ?? `Você pode receber ${access.dailyLimit} lead(s) por dia nesta faixa.`}
          </p>
        </div>
        <div className="rounded-[20px] border border-white/10 bg-white/[0.04] p-4 text-center">
          <p className="text-xs uppercase text-slate-500">Limite diário</p>
          <p className="mt-1 text-3xl font-semibold text-[#FFB620]">{access.dailyLimit}</p>
        </div>
      </div>
      <div className="mt-5">
        <p className="mb-3 text-sm font-medium text-white">Requisitos do próximo nível</p>
        <div className="grid gap-2 sm:grid-cols-2">
          {access.missingRequirements.map((item) => (
            <div key={item} className="flex items-center gap-2 rounded-2xl border border-white/10 bg-white/[0.035] px-3 py-2 text-sm text-slate-300">
              <Target className="size-4 text-[#FFB620]" /> {item}
            </div>
          ))}
        </div>
      </div>
    </GlassCard>
  );
}

export function StatusPill({ status }: { status: ModuleStatus }) {
  const map = {
    locked: ["Bloqueado", "border-slate-600 bg-slate-500/10 text-slate-300"],
    in_progress: ["Em andamento", "border-[#38BDF8]/30 bg-[#38BDF8]/10 text-[#7DD3FC]"],
    completed: ["Concluído", "border-[#22C55E]/30 bg-[#22C55E]/10 text-[#86EFAC]"],
    failed: ["Reprovado", "border-[#EF4444]/30 bg-[#EF4444]/10 text-[#FCA5A5]"],
  } satisfies Record<ModuleStatus, [string, string]>;

  return (
    <Badge className={map[status][1]} variant="outline">
      {map[status][0]}
    </Badge>
  );
}

export function TrainingModuleCard({ module }: { module: TrainingModule }) {
  const locked = module.status === "locked";
  return (
    <GlassCard className="flex min-h-[320px] flex-col p-0">
      <div className="relative min-h-28 overflow-hidden rounded-t-[24px] border-b border-white/10 bg-[#0B1729] p-5">
        <div className="absolute inset-0 opacity-80 [background:radial-gradient(circle_at_20%_10%,rgba(255,182,32,0.25),transparent_12rem),radial-gradient(circle_at_90%_20%,rgba(56,189,248,0.16),transparent_12rem)]" />
        <div className="relative flex items-start justify-between gap-3">
          <div>
            <p className="text-xs font-semibold uppercase tracking-[0.18em] text-[#FFB620]">Módulo {module.order}</p>
            <h3 className="mt-2 text-xl font-semibold text-white">{module.title}</h3>
          </div>
          <StatusPill status={module.status} />
        </div>
      </div>
      <div className="flex flex-1 flex-col p-5">
        <p className="text-sm leading-6 text-slate-300">{module.description}</p>
        <div className="mt-5">
          <div className="mb-2 flex items-center justify-between text-xs text-slate-400">
            <span>Progresso</span>
            <span>{module.progress}%</span>
          </div>
          <Progress value={module.progress} className="h-2 bg-white/10" />
        </div>
        <div className="mt-5 flex flex-wrap gap-2">
          <Badge variant="outline">{module.lessons.length} aulas</Badge>
          <Badge variant="outline">{module.requiredScore}% mínimo</Badge>
          {module.isEliminatory ? <Badge className="border-[#EF4444]/30 bg-[#EF4444]/10 text-[#FCA5A5]" variant="outline">Eliminatório</Badge> : null}
        </div>
        <Button asChild className="mt-auto w-full rounded-2xl" disabled={locked}>
          <Link href={locked ? "/app/training" : `/app/training/${module.slug}`}>
            {locked ? <Lock className="size-4" /> : <PlayCircle className="size-4" />}
            {locked ? "Bloqueado" : "Abrir módulo"}
          </Link>
        </Button>
      </div>
    </GlassCard>
  );
}

export function LessonCard({ title, content, duration, href }: { title: string; content: string; duration: number; href?: string }) {
  return (
    <div className="rounded-[20px] border border-white/10 bg-white/[0.035] p-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <h3 className="font-medium text-white">{title}</h3>
          <p className="mt-1 text-sm leading-6 text-slate-400">{content}</p>
        </div>
        <Badge variant="outline">{duration} min</Badge>
      </div>
      {href ? (
        <Button asChild className="mt-4 rounded-2xl" variant="outline">
          <a href={href} target="_blank" rel="noreferrer">
            <Video className="size-4" /> Assistir aula
          </a>
        </Button>
      ) : null}
    </div>
  );
}

export function VideoEmbedCard({ title, url }: { title: string; url?: string }) {
  if (!url) {
    return (
      <div className="flex aspect-video items-center justify-center rounded-[24px] border border-dashed border-white/15 bg-white/[0.035] text-sm text-slate-400">
        Aula configurável para a próxima fase
      </div>
    );
  }

  return (
    <iframe
      title={title}
      src={url}
      className="aspect-video w-full rounded-[24px] border border-white/10 bg-black"
      allow="accelerometer;gyroscope;autoplay;encrypted-media;picture-in-picture"
      allowFullScreen
    />
  );
}

export function ScoreBreakdown({ report }: { report: EvaluationReport }) {
  const rows = Object.entries(report.scores);
  const maxByKey: Record<string, number> = {
    produto: 20,
    preco: 15,
    compliance: 20,
    spin: 15,
    consultiva: 10,
    objecoes: 10,
    comunicacao: 5,
    crm: 5,
  };

  return (
    <div className="grid gap-3">
      {rows.map(([key, score]) => {
        const max = maxByKey[key] ?? 20;
        return (
          <div key={key}>
            <div className="mb-2 flex items-center justify-between text-sm">
              <span className="capitalize text-slate-300">{key}</span>
              <span className="text-white">{Math.round(score)}/{max}</span>
            </div>
            <Progress value={(score / max) * 100} className="h-2 bg-white/10" />
          </div>
        );
      })}
    </div>
  );
}

export function EvaluationRadar({ report }: { report: EvaluationReport }) {
  return (
    <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
      {Object.entries(report.scores).map(([key, score]) => (
        <div key={key} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3 text-center">
          <p className="text-xs capitalize text-slate-400">{key}</p>
          <p className="mt-1 text-xl font-semibold text-[#FFB620]">{Math.round(score)}</p>
        </div>
      ))}
    </div>
  );
}

export function ComplianceAlert({ findings }: { findings: ComplianceFinding[] }) {
  if (!findings.length) return null;

  return (
    <div className="space-y-3">
      {findings.map((finding) => (
        <div
          key={`${finding.phrase}-${finding.reason}`}
          className={cn(
            "rounded-[20px] border p-4",
            finding.severity === "critical"
              ? "border-[#EF4444]/35 bg-[#EF4444]/12"
              : "border-[#F59E0B]/35 bg-[#F59E0B]/12"
          )}
        >
          <div className="flex items-start gap-3">
            <ShieldAlert className={cn("mt-0.5 size-5", finding.severity === "critical" ? "text-[#FCA5A5]" : "text-[#FCD34D]")} />
            <div className="min-w-0 flex-1">
              <p className="font-medium text-white">Risco de compliance detectado: “{finding.phrase}”</p>
              <p className="mt-1 text-sm leading-6 text-slate-300">{finding.reason}</p>
              <div className="mt-3 rounded-2xl border border-white/10 bg-[#081020]/60 p-3 text-sm text-slate-200">
                Troque por: {finding.safeResponse}
              </div>
            </div>
            <Button
              type="button"
              variant="ghost"
              size="icon"
              aria-label="Copiar resposta segura"
              onClick={() => navigator.clipboard?.writeText(finding.safeResponse)}
            >
              <Copy className="size-4" />
            </Button>
          </div>
        </div>
      ))}
    </div>
  );
}

export function LeadCard({ lead }: { lead: Lead }) {
  return (
    <GlassCard className="p-4">
      <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
        <div>
          <div className="flex flex-wrap items-center gap-2">
            <Badge variant="outline">{lead.type}</Badge>
            <Badge className={lead.urgency === "Alta" ? "border-[#EF4444]/30 bg-[#EF4444]/10 text-[#FCA5A5]" : "border-white/10 bg-white/[0.04]"} variant="outline">
              {lead.urgency}
            </Badge>
          </div>
          <h3 className="mt-3 text-lg font-semibold text-white">{lead.name}</h3>
          <p className="text-sm text-slate-400">{lead.company} • {lead.livesCount} vidas</p>
          <p className="mt-3 text-sm leading-6 text-slate-300">{lead.pain}</p>
        </div>
        <div className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3 text-center">
          <p className="text-xs text-slate-500">Lead score</p>
          <p className="text-2xl font-semibold text-[#FFB620]">{lead.leadScore}</p>
        </div>
      </div>
      <div className="mt-4 flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
        <p className="text-sm text-slate-400">Próximo passo: <span className="text-slate-200">{lead.nextStep}</span></p>
        <Button asChild className="rounded-2xl" variant="outline">
          <Link href={`/app/leads/${lead.id}`}>
            Abrir lead <ChevronRight className="size-4" />
          </Link>
        </Button>
      </div>
    </GlassCard>
  );
}

export function CRMRequiredFields({ record }: { record: CrmRecord }) {
  const result = validateCrm(record);
  return (
    <GlassCard className="p-4">
      <div className="flex items-center gap-3">
        <FileCheck2 className={cn("size-5", result.completed ? "text-[#22C55E]" : "text-[#FFB620]")} />
        <div>
          <h3 className="font-medium text-white">{result.completed ? "CRM completo" : "Campos obrigatórios pendentes"}</h3>
          <p className="text-sm text-slate-400">
            {result.completed ? "Lead elegível para manter prioridade." : "Sem CRM completo, a entrega de leads é reduzida."}
          </p>
        </div>
      </div>
      {!result.completed ? (
        <div className="mt-4 flex flex-wrap gap-2">
          {result.missing.map((field) => (
            <Badge key={field} variant="outline">{field}</Badge>
          ))}
        </div>
      ) : null}
    </GlassCard>
  );
}

export function EmptyState({
  title,
  description,
  action,
}: {
  title: string;
  description: string;
  action?: React.ReactNode;
}) {
  return (
    <div className="flex min-h-[280px] flex-col items-center justify-center rounded-[24px] border border-dashed border-white/15 bg-white/[0.025] p-8 text-center">
      <Sparkles className="size-9 text-[#FFB620]" />
      <h3 className="mt-4 text-lg font-semibold text-white">{title}</h3>
      <p className="mt-2 max-w-md text-sm leading-6 text-slate-400">{description}</p>
      {action ? <div className="mt-5">{action}</div> : null}
    </div>
  );
}

export function LoadingSkeleton() {
  return (
    <div className="grid gap-4 md:grid-cols-3">
      <Skeleton className="h-40 rounded-[24px] bg-white/10" />
      <Skeleton className="h-40 rounded-[24px] bg-white/10" />
      <Skeleton className="h-40 rounded-[24px] bg-white/10" />
    </div>
  );
}

export function CertificatePreview({ ready }: { ready: boolean }) {
  return (
    <div className="relative overflow-hidden rounded-[28px] border border-[#FFB620]/35 bg-[#071426] p-8 shadow-2xl shadow-black/30">
      <div className="absolute inset-0 [background:radial-gradient(circle_at_18%_10%,rgba(255,182,32,0.24),transparent_15rem),radial-gradient(circle_at_85%_20%,rgba(56,189,248,0.14),transparent_18rem)]" />
      <div className="relative">
        <div className="flex items-center gap-3">
          <div className="gold-gradient flex size-12 items-center justify-center rounded-2xl text-[#081020]">
            <Award className="size-6" />
          </div>
          <div>
            <p className="text-xs uppercase tracking-[0.24em] text-[#FFB620]">YATTA Academy</p>
            <h3 className="text-xl font-semibold text-white">Especialista MobiMedical</h3>
          </div>
        </div>
        <p className="mt-10 text-sm text-slate-400">Certificado profissional concedido a</p>
        <p className="mt-2 text-3xl font-semibold text-white">Lucas Ferreira</p>
        <p className="mt-4 max-w-xl text-sm leading-6 text-slate-300">
          {ready
            ? "Critérios completos: produto, preços, compliance, simulações e CRM."
            : "Complete os requisitos para gerar o certificado visual e liberar contas prioritárias."}
        </p>
        <Badge className="mt-8" variant={ready ? "default" : "outline"}>{ready ? "Certificado ativo" : "Em validação"}</Badge>
      </div>
    </div>
  );
}

export function AIInsightCard({ title, body, href }: { title: string; body: string; href?: string }) {
  const content = (
    <GlassCard className="p-4">
      <div className="flex items-start gap-3">
        <div className="gold-gradient flex size-10 items-center justify-center rounded-2xl text-[#081020]">
          <Sparkles className="size-5" />
        </div>
        <div className="min-w-0">
          <h3 className="font-medium text-white">{title}</h3>
          <p className="mt-1 text-sm leading-6 text-slate-400">{body}</p>
        </div>
        {href ? <ArrowRight className="ml-auto size-4 text-slate-500" /> : null}
      </div>
    </GlassCard>
  );

  return href ? <Link href={href}>{content}</Link> : content;
}

export function PriceRow({ price }: { price: ProductPrice }) {
  return (
    <div className="flex items-center justify-between gap-4 rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
      <div>
        <p className="font-medium text-white">{price.name}</p>
        <p className="mt-1 text-xs uppercase tracking-[0.16em] text-slate-500">{price.category}</p>
      </div>
      <p className="text-right text-sm font-semibold text-[#FFB620]">{price.priceLabel}</p>
    </div>
  );
}

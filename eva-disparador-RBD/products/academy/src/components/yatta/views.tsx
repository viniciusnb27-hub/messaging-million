"use client";

import Image from "next/image";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Activity,
  AlertTriangle,
  ArrowRight,
  Award,
  BarChart3,
  Bot,
  Check,
  CheckCircle2,
  Gamepad2,
  History,
  Lock,
  PlayCircle,
  Plus,
  RotateCcw,
  Send,
  ShieldAlert,
  Target,
  Users,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Progress } from "@/components/ui/progress";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Conversation,
  ConversationContent,
  ConversationScrollButton,
} from "@/components/ai-elements/conversation";
import { Message, MessageContent, MessageResponse } from "@/components/ai-elements/message";
import { GlossaryHint, GlossaryText } from "@/components/yatta/glossary-text";
import { PerformanceChart } from "@/components/yatta/performance-chart";
import {
  AIInsightCard,
  CRMRequiredFields,
  CertificatePreview,
  ComplianceAlert,
  ComplianceBadge,
  EvaluationRadar,
  GlassCard,
  LeadAccessCard,
  LeadCard,
  LevelTimeline,
  MetricCard,
  PageHeader,
  PriceRow,
  ProgressRing,
  ScoreBreakdown,
  VideoEmbedCard,
} from "@/components/yatta/primitives";
import {
  ctas,
  leadLevels,
} from "@/lib/data/content";
import {
  detectComplianceRisks,
  evaluateQuiz,
  getLearningModuleForQuizBlock,
  getLeadAccess,
  getNextBestAction,
  suggestProduct,
  validateCrm,
} from "@/lib/rules/scoring";
import type { AdminStudentDetail, CrmRecord, EvaluationReport, LeadType, Seller, SimulationSessionSummary } from "@/lib/types";
import { cn } from "@/lib/utils";
import { getAiErrorMessage, isTechnicalAiFailure } from "@/lib/ai/client-error";
import { useAcademySession, useSessionSeller } from "@/components/yatta/session-context";
import { useAcademyData } from "@/components/yatta/use-academy-data";

type ChatMessage = {
  id: string;
  role: "user" | "assistant";
  text: string;
};

const emptyTranscript = "";

function formatCurrency(value: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(value);
}

type ModuleCheckpoint = {
  title: string;
  body: string;
  options: string[];
  correctIndex: number;
  success: string;
  retry: string;
  practiceBody: string;
  practiceExample: string;
  summaryBullets: string[];
};

type ModuleStep =
  | {
      type: "intro" | "content" | "practice";
      title: string;
      body: string;
      example: string;
      videoEmbedUrl?: string;
      lessonId?: string;
    }
  | {
      type: "question";
      title: string;
      body: string;
      options: string[];
      correctIndex: number;
      success: string;
      retry: string;
    }
  | {
      type: "summary";
      title: string;
      body: string;
      bullets: string[];
    };

const moduleCheckpoints: Record<string, ModuleCheckpoint> = {
  "produto-mobimedical": {
    title: "Qual explicação posiciona melhor a MobiMedical?",
    body: "Cliente: Isso é só consulta online?",
    options: [
      "Sim, é uma consulta online mais barata.",
      "Não. É acesso rápido à saúde, cuidado preventivo e gestão assistencial com limites clínicos claros.",
      "É um plano de saúde que substitui tudo.",
      "É uma forma de garantir receita e atestado.",
    ],
    correctIndex: 1,
    success: "Boa. Você posicionou valor sem transformar o produto em promessa clínica.",
    retry: "Quase. A MobiMedical não é só consulta online e também não substitui plano, laudos ou avaliação profissional.",
    practiceBody: "Explique a MobiMedical em uma frase simples para um cliente que nunca ouviu falar do produto.",
    practiceExample: "A MobiMedical ajuda empresas e famílias a acessarem cuidado médico digital com suporte humano, indicadores e encaminhamentos quando indicados.",
    summaryBullets: [
      "A MobiMedical combina acesso à saúde, cuidado preventivo e gestão assistencial.",
      "O atendimento pode incluir P.A. digital, clínico geral, médico da família, pediatria e apoio psicológico orientativo.",
      "Prescrição, encaminhamento e orientação presencial dependem de avaliação profissional.",
    ],
  },
  "compliance-limites": {
    title: "Qual resposta é mais segura?",
    body: "Cliente: Vocês dão atestado?",
    options: [
      "Sim, o médico sempre dá.",
      "Depende da avaliação médica e da conduta do profissional.",
      "Sim, se o cliente pedir.",
      "Sim, é garantido pelo plano.",
    ],
    correctIndex: 1,
    success: "Perfeito. Essa resposta é segura e profissional.",
    retry: "Essa resposta pode gerar risco. Nunca garanta atestado. Use sempre a avaliação profissional como limite.",
    practiceBody: "Escolha uma resposta segura quando o cliente pedir promessa de receita, atestado ou cura.",
    practiceExample: "A prescrição ou atestado só ocorre quando clinicamente indicado e conforme avaliação do profissional.",
    summaryBullets: [
      "Não prometa atestado, receita, cura, fila zero ou resultado clínico.",
      "Use linguagem segura: quando clinicamente indicado e conforme avaliação profissional.",
      "NR-1 apoia a estratégia de saúde ocupacional, mas não substitui PGR, PCMSO, laudos ou gestão técnica de SST.",
    ],
  },
  "spin-selling": {
    title: "Qual pergunta vem antes do preço?",
    body: "Cliente: Antes de qualquer coisa, quanto custa isso?",
    options: [
      "O combo é R$ 49,90 por vida. Quer fechar agora?",
      "Antes de valores, quantas vidas, turnos e qual dor de acesso médico vocês vivem hoje?",
      "Consigo prometer atendimento imediato para todos os casos.",
      "Se estiver caro, eu já começo aplicando desconto.",
    ],
    correctIndex: 1,
    success: "Boa. SPIN exige diagnóstico antes de proposta.",
    retry: "Ainda não. No SPIN, o preço vem depois de entender a Situação, o Problema, o Impacto do problema e o Benefício esperado.",
    practiceBody: "Monte três perguntas de diagnóstico antes de apresentar qualquer valor.",
    practiceExample: "Quantas vidas vocês têm, quais turnos operam e qual impacto as faltas ou deslocamentos médicos geram hoje?",
    summaryBullets: [
      "Situação entende cenário, vidas, turnos e operação.",
      "Problema identifica dor real: acesso, absenteísmo, saúde mental ou baixa adesão.",
      "Benefício esperado ajuda o cliente a dizer qual resultado positivo quer alcançar antes do preço.",
    ],
  },
  "venda-consultiva": {
    title: "Qual sequência é realmente consultiva?",
    body: "Você já ouviu a dor inicial do cliente e precisa conduzir a conversa.",
    options: [
      "Listar funcionalidades, falar preço e esperar resposta.",
      "Entender contexto, identificar dor, quantificar impacto, conectar solução, apresentar valor, preço e próximo passo.",
      "Evitar perguntas para não alongar a reunião.",
      "Oferecer desconto antes de entender o problema.",
    ],
    correctIndex: 1,
    success: "Boa condução. A conversa consultiva reduz ruído e aumenta confiança.",
    retry: "Revise o fluxo: contexto, dor, impacto, solução, valor, preço, objeções e próximo passo.",
    practiceBody: "Transforme uma apresentação de produto em uma conversa com perguntas, impacto e valor.",
    practiceExample: "Pelo que você descreveu, o problema não é só consulta: é tempo parado, baixa adesão e falta de indicador para gestão.",
    summaryBullets: [
      "Venda consultiva começa pelo contexto do cliente, não pelo pitch.",
      "A solução só deve ser conectada depois que a dor estiver clara.",
      "Preço ganha sentido quando o impacto e o valor já foram quantificados.",
    ],
  },
  "oratoria-comunicacao": {
    title: "Qual fala demonstra melhor comunicação?",
    body: "O cliente parece confuso depois da sua explicação.",
    options: [
      "Vou repetir tudo mais rápido para caber no seu tempo.",
      "Posso simplificar? Em resumo, a MobiMedical dá acesso digital à saúde com suporte humano e limites clínicos claros.",
      "Isso é simples, acho que você não entendeu.",
      "Vou mandar uma tabela e depois você interpreta.",
    ],
    correctIndex: 1,
    success: "Boa. Clareza, pausa e empatia ajudam o cliente a acompanhar.",
    retry: "Cuidado com pressa, jargão e tom defensivo. Oratória comercial precisa simplificar sem infantilizar.",
    practiceBody: "Reescreva sua explicação em até 20 segundos, com clareza e sem jargão.",
    practiceExample: "A ideia é simples: dar acesso rápido a cuidado médico digital e ajudar a empresa a gerir saúde com indicadores consolidados.",
    summaryBullets: [
      "Boa comunicação combina clareza, objetividade, tom, pausa e escuta.",
      "Se o cliente não acompanhou, simplifique e cheque entendimento.",
      "Segurança vem de explicar bem, não de falar mais alto ou mais rápido.",
    ],
  },
  "analise-transacional": {
    title: "Como voltar para Adulto-Adulto?",
    body: "Cliente irritado: Isso é só mais uma telemedicina cara.",
    options: [
      "Responder no mesmo tom para mostrar firmeza.",
      "Validar a preocupação, trazer um dado objetivo e fazer uma pergunta de diagnóstico.",
      "Ironizar a comparação para quebrar a objeção.",
      "Prometer resultado clínico para reduzir resistência.",
    ],
    correctIndex: 1,
    success: "Exato. Você trouxe a conversa de volta para Adulto-Adulto.",
    retry: "Evite entrar em Pai Crítico ou Criança Rebelde. Volte para calma, dado e pergunta objetiva.",
    practiceBody: "Reescreva uma resposta defensiva para uma resposta Adulto-Adulto.",
    practiceExample: "Entendo a comparação. Para avaliar se faz sentido, posso entender quantas vidas vocês têm e qual problema de acesso médico querem resolver?",
    summaryBullets: [
      "Pai Crítico julga; Criança Rebelde reage; Criança Insegura recua.",
      "Adulto-Adulto é calmo, objetivo, consultivo e baseado em dados.",
      "Objeção emocional deve virar diagnóstico, não disputa.",
    ],
  },
  objecoes: {
    title: "Como tratar 'Está caro'?",
    body: "Cliente compara preço sem considerar impacto operacional.",
    options: [
      "Dar desconto imediatamente para não perder a venda.",
      "Retomar a dor, quantificar impacto e comparar custo-benefício com o cenário atual.",
      "Pressionar dizendo que a oferta acaba hoje.",
      "Prometer atestado para justificar o valor.",
    ],
    correctIndex: 1,
    success: "Boa. Objeção é sinal para aprofundar valor, não para prometer ou pressionar.",
    retry: "Ainda não. Trate objeção com diagnóstico, impacto e segurança comercial.",
    practiceBody: "Responda à objeção 'já tenho plano de saúde' sem atacar o plano atual.",
    practiceExample: "Faz sentido manter o plano. A pergunta é: onde hoje vocês ainda sofrem com acesso rápido, orientação inicial ou indicadores de uso?",
    summaryBullets: [
      "Objeções treinadas: preço, plano de saúde, adesão, NR-1, receita, atestado, psicologia e melhor plano.",
      "A resposta segura transforma resistência em pergunta de diagnóstico.",
      "Nunca use promessa clínica para vencer objeção.",
    ],
  },
  "fechamento-proximo-passo": {
    title: "Qual encerramento é correto?",
    body: "O cliente entendeu o valor, mas a conversa está terminando.",
    options: [
      "Qualquer coisa me chama.",
      "Posso montar uma simulação com o número de vidas e te enviar três cenários: básico, completo e escala?",
      "Então ficamos por aqui, depois você decide.",
      "Se não fechar agora, não consigo ajudar.",
    ],
    correctIndex: 1,
    success: "Boa. Fechamento profissional sempre conduz para um próximo passo claro.",
    retry: "Revise: a conversa não deve terminar sem CTA específico, útil e proporcional ao momento do cliente.",
    practiceBody: "Crie um CTA para B2B, um para B2C família e um para NR-1.",
    practiceExample: "Faz sentido eu montar uma simulação considerando o número de vidas da sua empresa?",
    summaryBullets: [
      "Nunca encerre uma conversa sem próximo passo.",
      "Bom CTA é claro, contextual e fácil de aceitar.",
      "Fechamento seguro conduz sem pressão agressiva.",
    ],
  },
  "biblioteca-pratica-comunicacao": {
    title: "Qual abertura combina com B2C e qual com B2B?",
    body: "Escolha a abordagem de abertura mais adequada para cada contexto.",
    options: [
      "Como dono, prefiro vender por família para manter minha autonomia? / Como empresário, a mensagem é a mesma.",
      "Seu filho precisa de atendimento rápido. Para a família, falamos em cuidado imediato e rotina; para empresa, falamos em impacto na operação e adesão dos times.",
      "No B2C explicamos só indicadores de absenteísmo; no B2B só falamos em emoção e atendimento rápido.",
      "B2C é só para jovens e B2B é só para RH que compra pacote fechado.",
    ],
    correctIndex: 1,
    success: "Perfeito. B2C pede clareza de rotina familiar e B2B pede impacto para gestão e operação.",
    retry: "Revise: no B2C, foque em conveniência e segurança para o dia a dia; no B2B, foque em indicador, escala e produtividade.",
    practiceBody: "Escreva duas aberturas: uma para mãe que procura telemedicina para o filho e outra para RH de empresa com 80 vidas.",
    practiceExample: "No B2B, comece com dados do negócio: faltas, custo de deslocamento e tempo sem atendimento.",
    summaryBullets: [
      "B2C: consumidor final, decisão mais pessoal e emocional.",
      "B2B: empresa, RH e liderança; decisão vinculada a impacto operacional e continuidade.",
      "A mesma oferta muda de tom e exemplo conforme o contexto.",
    ],
  },
};

function EvaAvatar({ variant = "hero" }: { variant?: "hero" | "compact" }) {
  const compact = variant === "compact";

  return (
    <div className={cn("relative shrink-0", compact ? "size-16" : "size-[190px] sm:size-[220px]")}>
      {!compact ? (
        <>
          <div className="absolute inset-[8%] rounded-full border border-[#FFB620]/25 bg-[#FFB620]/5 shadow-[0_0_54px_rgba(255,182,32,0.2)]" />
          <div className="absolute inset-[17%] rounded-full border border-[#FFB620]/15" />
          <div className="absolute inset-[29%] rounded-full border border-[#38BDF8]/15" />
        </>
      ) : <div className="absolute inset-0 rounded-full border border-[#FFB620]/25 bg-[#FFB620]/8" />}
      <Image
        src="/images/eva-yatta.png"
        alt="EVA, mentora de aprendizado da YATTA Academy"
        fill
        priority={!compact}
        sizes={compact ? "64px" : "220px"}
        className={cn("object-contain drop-shadow-[0_18px_26px_rgba(0,0,0,0.4)]", compact ? "scale-125" : "scale-110")}
      />
    </div>
  );
}

function EvaCoach({ message }: { message: string }) {
  return (
    <div className="flex items-center gap-3 border-b border-white/10 pb-4">
      <EvaAvatar variant="compact" />
      <div className="min-w-0">
        <p className="text-sm font-semibold text-white">EVA está com você</p>
        <p className="mt-1 text-sm leading-5 text-slate-400">{message}</p>
      </div>
    </div>
  );
}

export function DashboardView({ gamingUnavailable = false }: { gamingUnavailable?: boolean }) {
  const seller = useSessionSeller();
  const { gamingEnabled } = useAcademySession();
  const { data, loading, error } = useAcademyData(seller);
  const access = getLeadAccess(seller);
  const currentModule = data.trainingModules.find((module) => module.status === "in_progress")
    ?? data.trainingModules.find((module) => module.status !== "completed");
  const completedModules = data.trainingModules.filter((module) => module.status === "completed").length;
  const learningProgress = data.trainingModules.length
    ? Math.round(data.trainingModules.reduce((total, module) => total + module.progress, 0) / data.trainingModules.length)
    : 0;
  const improvementActions = [
    ...(seller.complianceStatus !== "safe" ? [{ label: "Revisar Compliance", detail: "Seu acesso a leads depende de corrigir esse risco.", href: "/app/training/compliance-limites", tone: "red" as const }] : []),
    ...data.quizLearning.recommendedModules.slice(0, 2).map((module) => ({
      label: `Estudar ${module.title}`,
      detail: module.reason,
      href: `/app/training/${module.slug}`,
      tone: "amber" as const,
    })),
    ...(seller.crmCompletionRate < 100 ? [{ label: "Completar o CRM", detail: "Campos incompletos reduzem sua capacidade de receber leads.", href: "/app/crm", tone: "blue" as const }] : []),
    ...(!seller.spinSimulationPassed ? [{ label: "Praticar diagnóstico SPIN", detail: "Faça perguntas antes de apresentar preço.", href: "/app/simulations", tone: "amber" as const }] : []),
    ...(seller.scoreTotal < 90 ? [{ label: "Refazer a prova de evolução", detail: "Use as explicações para consolidar produto, preço e abordagem.", href: "/app/quiz", tone: "amber" as const }] : []),
  ].slice(0, 4);

  return (
    <div className="grid gap-5 py-5 sm:gap-6 sm:py-6">
      {gamingUnavailable ? <p role="alert" className="rounded-2xl border border-[#F59E0B]/30 bg-[#F59E0B]/10 p-4 text-sm leading-6 text-[#FDE68A]"><AlertTriangle className="mr-2 inline size-4" />O Gaming MobiMedical ainda não está liberado para o seu usuário. Fale com a gestão da Academy para participar do grupo autorizado.</p> : null}
      <PageHeader
        eyebrow="Visão geral"
        title={`Olá, ${seller.name.split(" ")[0]}. Este é o seu próximo avanço.`}
        description="Acompanhe o score que você construiu, entenda o que está influenciando o resultado e escolha a melhor ação para evoluir."
        action={<Button asChild className="rounded-2xl"><Link href="/app/quiz">Testar meus conhecimentos <ArrowRight className="size-4" /></Link></Button>}
      />

      <section className="grid gap-4 xl:grid-cols-[1.15fr_0.85fr] xl:gap-5">
        <GlassCard className="relative overflow-hidden p-5 sm:p-8">
        <div className="absolute inset-0 [background:radial-gradient(circle_at_18%_12%,rgba(255,182,32,0.16),transparent_20rem)]" />
        <div className="relative grid grid-cols-[104px_minmax(0,1fr)] items-center gap-4 sm:grid-cols-[auto_1fr] sm:gap-8 lg:items-center">
          <div className="flex justify-center sm:justify-start"><div className="scale-[0.86] sm:scale-100"><ProgressRing value={seller.scoreTotal} label="score atual" /></div></div>
          <div className="min-w-0">
            <div className="flex flex-wrap items-center gap-2">
              <Badge className="border-[#FFB620]/25 bg-[#FFB620]/10 text-[#FFCF70]" variant="outline">{access.level.shortTitle}</Badge>
              <ComplianceBadge status={seller.complianceStatus} />
            </div>
            <h2 className="mt-3 text-xl font-semibold leading-tight text-white sm:mt-4 sm:text-2xl">Seu score atual é {seller.scoreTotal}.</h2>
            <p className="mt-2 text-sm leading-5 text-slate-300 sm:leading-6">{getNextBestAction(seller)}</p>
          </div>
          <div className="col-span-2 mt-1 grid grid-cols-3 gap-2 sm:mt-0 sm:gap-3">
            <div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-2.5 sm:rounded-[18px] sm:p-3"><p className="text-[11px] text-slate-500 sm:text-xs">Nível</p><p className="mt-1 text-sm font-semibold text-white sm:text-base">{access.level.id}</p></div>
            <div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-2.5 sm:rounded-[18px] sm:p-3"><p className="text-[11px] text-slate-500 sm:text-xs">Leads hoje</p><p className="mt-1 text-sm font-semibold text-white sm:text-base">{seller.leadsAssignedToday}/{seller.dailyLeadLimit}</p></div>
            <div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-2.5 sm:rounded-[18px] sm:p-3"><p className="text-[11px] text-slate-500 sm:text-xs">Próximo nível</p><p className="mt-1 text-sm font-semibold text-white sm:text-base">{access.nextLevel?.minScore ?? "Topo"}</p></div>
          </div>
        </div>
        </GlassCard>

        <GlassCard className="p-5 sm:p-6">
          <div className="flex items-start justify-between gap-4">
            <div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Aprendizado</p><h2 className="mt-2 text-xl font-semibold text-white">Seu próximo passo</h2></div>
            <div className="hidden lg:block"><EvaAvatar variant="compact" /></div>
          </div>
          <p className="mt-4 text-sm leading-6 text-slate-300">{currentModule ? `Módulo ${currentModule.order}: ${currentModule.title}` : "Seu catálogo de aprendizado será carregado aqui."}</p>
          <Progress value={learningProgress} className="mt-4 h-2.5 bg-white/10" />
          <div className="mt-2 flex justify-between text-xs text-slate-500"><span>{completedModules} módulo(s) concluído(s)</span><span>{learningProgress}%</span></div>
          <div className="mt-5 grid gap-3 sm:flex sm:flex-row">
            <Button asChild className="rounded-2xl"><Link href={currentModule ? `/app/training/${currentModule.slug}` : "/app/training"}>Continuar aprendizado <ArrowRight className="size-4" /></Link></Button>
            <Button asChild variant="outline" className="rounded-2xl"><Link href="/app/onboarding">Falar com a EVA</Link></Button>
          </div>
        </GlassCard>
      </section>

      {gamingEnabled ? <GlassCard className="relative overflow-hidden border-[#31C8CE]/28 bg-[#00A5BD]/[0.08] p-5 sm:p-6"><div className="absolute inset-0 opacity-65 [background:radial-gradient(circle_at_85%_20%,rgba(49,200,206,0.2),transparent_18rem)]" /><div className="relative flex flex-col gap-5 sm:flex-row sm:items-center sm:justify-between"><div className="flex gap-4"><div className="grid size-12 shrink-0 place-items-center rounded-2xl border border-[#31C8CE]/30 bg-[#06172C]/75 text-[#31C8CE]"><Gamepad2 className="size-6" /></div><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Gaming MobiMedical</p><h2 className="mt-2 text-xl font-semibold text-white">Operação Cuidado Real</h2><p className="mt-2 max-w-2xl text-sm leading-6 text-slate-300">Investigue operações, pratique decisões consultivas e aprenda com cada consequência, sem colocar a conversa real em risco.</p></div></div><Button asChild className="shrink-0 rounded-2xl"><Link href="/app/gaming">Entrar no jogo <ArrowRight className="size-4" /></Link></Button></div></GlassCard> : null}

      <GlassCard className="overflow-hidden p-6">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
          <div>
            <p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Ranking da Academy</p>
            <h2 className="mt-2 text-xl font-semibold text-white">Top 3 da plataforma</h2>
            <p className="mt-2 text-sm leading-6 text-slate-400">Uma competição saudável: desempenho alto só aparece aqui quando o compliance está seguro.</p>
          </div>
          <Award className="size-7 text-[#FFB620]" aria-hidden="true" />
        </div>
        {loading ? (
          <div className="mt-5 grid gap-3 sm:grid-cols-3">{[0, 1, 2].map((index) => <div key={index} className="h-24 animate-pulse rounded-[18px] border border-white/10 bg-white/[0.035]" />)}</div>
        ) : data.leaderboard.length ? (
          <div className="mt-5 grid gap-3 sm:grid-cols-3">
            {data.leaderboard.map((entry, index) => {
              const position = index + 1;
              const positionStyle = position === 1 ? "border-[#FFB620]/40 bg-[#FFB620]/10" : position === 2 ? "border-slate-300/25 bg-slate-200/[0.06]" : "border-[#FF8A00]/25 bg-[#FF8A00]/[0.06]";
              return (
                <div key={`${entry.displayName}-${entry.scoreTotal}`} className={cn("rounded-[18px] border p-4", positionStyle)}>
                  <div className="flex items-center justify-between gap-3"><span className="text-sm font-semibold text-[#FFCF70]">#{position}</span><Badge variant="outline">Nível {entry.currentLevel}</Badge></div>
                  <p className="mt-4 truncate font-semibold text-white">{entry.displayName}</p>
                  <p className="mt-1 text-sm text-slate-300"><span className="font-semibold text-[#FFCF70]">{entry.scoreTotal}</span> pontos</p>
                </div>
              );
            })}
          </div>
        ) : (
          <div className="mt-5 rounded-[18px] border border-dashed border-white/10 bg-white/[0.025] p-4 text-sm leading-6 text-slate-400">O ranking aparece assim que houver alunos com score e compliance seguro.</div>
        )}
      </GlassCard>

      <section className="grid gap-5 lg:grid-cols-[1fr_1fr]">
        <GlassCard className="p-6">
          <div className="flex items-center justify-between gap-3"><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Diagnóstico do score</p><h2 className="mt-2 text-xl font-semibold text-white">O que está influenciando seu resultado</h2></div><BarChart3 className="size-5 text-[#FFB620]" /></div>
          <div className="mt-5 grid gap-3">
            {[
              ["Compliance", seller.complianceStatus === "safe" ? "Seguro" : "Precisa de correção", seller.complianceStatus === "safe" ? "text-[#86EFAC]" : "text-[#FCA5A5]"],
              ["Simulações aprovadas", `${seller.simulationsPassed}`, "text-white"],
              ["CRM completo", `${seller.crmCompletionRate}%`, seller.crmCompletionRate === 100 ? "text-[#86EFAC]" : "text-[#FCD34D]"],
              ["Conversão real", `${seller.conversionRate}%`, "text-white"],
            ].map(([label, value, tone]) => <div key={label} className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] px-4 py-3"><span className="text-sm text-slate-300">{label}</span><span className={`text-sm font-semibold ${tone}`}>{value}</span></div>)}
          </div>
          <div className="mt-5 border-t border-white/10 pt-5"><p className="text-sm font-medium text-white">Atividades que formaram este score</p>{loading ? <p className="mt-3 text-sm text-slate-400">Carregando histórico...</p> : error ? <p className="mt-3 text-sm text-[#FCD34D]">Não foi possível carregar o histórico agora.</p> : data.scoreEvents.length ? <div className="mt-3 grid gap-2">{data.scoreEvents.slice(0, 4).map((event) => <div key={event.id} className="flex items-start gap-3 text-sm"><span className={cn("mt-0.5 min-w-12 rounded-lg px-2 py-1 text-center text-xs font-semibold", event.delta > 0 ? "bg-[#22C55E]/10 text-[#86EFAC]" : event.delta < 0 ? "bg-[#EF4444]/10 text-[#FCA5A5]" : "bg-white/[0.06] text-slate-400")}>{event.delta > 0 ? `+${event.delta}` : event.delta}</span><span className="leading-5 text-slate-300">{event.reason}<span className="block text-xs text-slate-500">Score após a atividade: {event.scoreAfter}</span></span></div>)}</div> : <p className="mt-3 text-sm text-slate-400">Ainda não há atividades registradas. Faça a prova ou uma simulação para começar seu histórico.</p>}</div>
        </GlassCard>

        <GlassCard className="p-6">
          <div className="flex items-start justify-between gap-3"><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Plano de evolução</p><h2 className="mt-2 text-xl font-semibold text-white">O que fazer para melhorar</h2></div><Target className="size-5 text-[#FFB620]" /></div>
          <div className="mt-5 grid gap-3">
            {improvementActions.length ? improvementActions.map((action) => <Link key={action.label} href={action.href} className="group rounded-[18px] border border-white/10 bg-white/[0.035] p-4 transition hover:border-[#FFB620]/35 hover:bg-[#FFB620]/[0.06]"><div className="flex items-start justify-between gap-3"><div><p className={cn("font-medium", action.tone === "red" ? "text-[#FCA5A5]" : "text-white")}>{action.label}</p><p className="mt-1 text-sm leading-5 text-slate-400">{action.detail}</p></div><ArrowRight className="mt-1 size-4 text-slate-500 transition group-hover:translate-x-1 group-hover:text-[#FFB620]" /></div></Link>) : <div className="rounded-[18px] border border-[#22C55E]/25 bg-[#22C55E]/10 p-4 text-sm leading-6 text-[#BBF7D0]">Seu score está consistente. Mantenha o CRM completo, pratique as simulações e preserve o compliance.</div>}
          </div>
        </GlassCard>
      </section>

      <GlassCard className="border-[#FFB620]/25 bg-[#FFB620]/[0.06] p-6">
        <div className="flex flex-col gap-5 lg:flex-row lg:items-center lg:justify-between"><div><div className="flex items-center gap-2 text-[#FFB620]"><Award className="size-5" /><p className="text-xs font-semibold uppercase tracking-[0.16em]">Teste seus conhecimentos e melhore seu score</p></div><h2 className="mt-3 text-2xl font-semibold text-white">Uma prova de evolução, quantas vezes você precisar.</h2><p className="mt-2 max-w-3xl text-sm leading-6 text-slate-300">Refaça o teste para consolidar o produto, revisar preços e aprender com cada erro. Sua melhor performance pode elevar seu score; erros de compliance continuam sendo tratados como eliminatórios.</p>{data.quizLearning.attemptCount ? <p className="mt-3 text-xs text-[#FFCF70]">Você já realizou {data.quizLearning.attemptCount} tentativa(s). Último resultado: {data.quizLearning.latestScore}%.</p> : null}</div><Button asChild className="shrink-0 rounded-2xl"><Link href="/app/quiz">Abrir prova de evolução <ArrowRight className="size-4" /></Link></Button></div>
      </GlassCard>

      {data.quizLearning.errors.length ? <GlassCard className="p-6"><div className="flex items-start justify-between gap-3"><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Revisão personalizada</p><h2 className="mt-2 text-xl font-semibold text-white">Questões que você errou na última tentativa</h2></div><ShieldAlert className="size-5 text-[#FCD34D]" /></div><div className="mt-5 grid gap-3 md:grid-cols-2">{data.quizLearning.errors.slice(0, 4).map((error) => <div key={error.questionId} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-4"><Badge variant="outline">{error.block}</Badge><p className="mt-3 text-sm font-medium leading-5 text-white">{error.question}</p><p className="mt-2 text-xs leading-5 text-slate-400">Resposta correta: <span className="text-[#BBF7D0]">{error.correctAnswer}</span></p><p className="mt-2 text-xs leading-5 text-slate-400">{error.explanation}</p>{error.moduleSlug ? <Link href={`/app/training/${error.moduleSlug}`} className="mt-3 inline-flex items-center gap-1 text-xs font-semibold text-[#FFCF70] hover:text-white">Estudar {error.moduleTitle} <ArrowRight className="size-3" /></Link> : null}</div>)}</div><Button asChild variant="outline" className="mt-5 rounded-2xl"><Link href="/app/quiz">Refazer a prova <RotateCcw className="size-4" /></Link></Button></GlassCard> : null}
    </div>
  );
}

export function TrainingView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const modules = data.trainingModules;

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Aprendizado"
        title="Seu caminho de aprendizado"
        description="Siga um módulo por vez. Leia uma ideia curta, responda uma pergunta simples e avance com segurança."
        action={<Button asChild className="rounded-2xl"><Link href="/app/training/compliance-limites">Continuar</Link></Button>}
      />
      <GlassCard className="p-4 sm:p-5">
        <div className="grid gap-3">
          {modules.length === 0 ? (
            <div className="rounded-[20px] border border-dashed border-white/10 bg-white/[0.025] p-6 text-sm text-slate-400">
              Nenhum modulo publicado no banco da Academy. Rode as migrations e o seed do catalogo.
            </div>
          ) : modules.map((module) => {
            const isCurrent = module.slug === "compliance-limites";
            const isLocked = module.status === "locked";
            return (
              <Link
                key={module.id}
                href={isLocked ? "/app/training" : `/app/training/${module.slug}`}
                className={cn(
                  "grid gap-4 rounded-[20px] border p-4 transition sm:grid-cols-[auto_1fr_auto] sm:items-center",
                  isCurrent
                    ? "border-[#FFB620]/40 bg-[#FFB620]/10"
                    : "border-white/10 bg-white/[0.03] hover:border-white/20 hover:bg-white/[0.055]",
                  isLocked && "pointer-events-none opacity-60"
                )}
              >
                <div className={cn("grid size-11 place-items-center rounded-2xl border", isCurrent ? "border-[#FFB620]/40 bg-[#FFB620]/12 text-[#FFB620]" : "border-white/10 text-slate-400")}>
                  {isLocked ? <Lock className="size-5" /> : module.status === "completed" ? <Check className="size-5" /> : module.order}
                </div>
                <div>
                  <p className="font-semibold text-white">Módulo {module.order} - {module.title}</p>
                  <p className="mt-1 text-sm text-slate-400">
                    {isCurrent ? "Próxima etapa. Continue daqui." : module.description}
                  </p>
                </div>
                <Badge variant={isCurrent ? "default" : "outline"}>
                  {isLocked ? "Bloqueado" : module.status === "completed" ? "Concluído" : isCurrent ? "Continuar" : "Em andamento"}
                </Badge>
              </Link>
            );
          })}
        </div>
      </GlassCard>
    </div>
  );
}

export function JourneyView() {
  const seller = useSessionSeller();
  const access = getLeadAccess(seller);

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Jornada"
        title="Seu caminho até Especialista MobiMedical"
        description="Você está no Nível 3. Para chegar ao Nível 4, conclua uma simulação avançada, mantenha compliance em dia e atinja 90 pontos de score."
        action={<Button asChild className="rounded-2xl"><Link href="/app/simulations/rh-nr1">Cumprir próximo requisito</Link></Button>}
      />
      <LeadAccessCard access={access} />
      <GlassCard>
        <h2 className="text-xl font-semibold text-white">Timeline de evolução</h2>
        <p className="mt-2 text-sm text-slate-400">Cada nível libera leads melhores, sempre com segurança comercial.</p>
        <div className="mt-6">
          <LevelTimeline levels={leadLevels} access={access} />
        </div>
      </GlassCard>
      <div className="grid gap-4 lg:grid-cols-3">
        {leadLevels.slice(1).map((level) => (
          <GlassCard key={level.id} className={cn("p-5", level.id === access.level.id && "border-[#FFB620]/35 bg-[#FFB620]/8")}>
            <Badge variant={level.id <= access.level.id ? "default" : "outline"}>Nível {level.id}</Badge>
            <h3 className="mt-3 text-lg font-semibold text-white">{level.shortTitle}</h3>
            <p className="mt-2 text-sm leading-6 text-slate-400">{level.description}</p>
            <div className="mt-4 grid gap-2">
              {level.requirements.slice(0, 3).map((requirement) => (
                <div key={requirement} className="flex items-start gap-2 text-sm text-slate-300">
                  <CheckCircle2 className="mt-0.5 size-4 text-[#FFB620]" />
                  {requirement}
                </div>
              ))}
            </div>
          </GlassCard>
        ))}
      </div>
    </div>
  );
}

export function OnboardingView() {
  const steps = [
    { title: "Completar perfil", status: "Concluído", reward: "+30 XP" },
    { title: "Assistir vídeo de boas-vindas", status: "Concluído", reward: "+50 XP" },
    { title: "Fazer diagnóstico inicial", status: "Agora", reward: "+80 XP" },
    { title: "Concluir compliance", status: "Bloqueia leads", reward: "+120 XP" },
    { title: "Fazer primeira simulação", status: "Desbloqueio", reward: "+150 XP" },
    { title: "Receber plano de evolução", status: "Final", reward: "Plano EVA" },
  ];

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Onboarding EVA"
        title="Antes dos primeiros leads, vamos validar sua base"
        description="Bem-vindo à YATTA Academy. Eu sou a EVA, sua mentora de aprendizado. Vou te ajudar a entender o produto, praticar comunicação e validar seu nível comercial."
      />
      <section className="grid gap-6 xl:grid-cols-[0.9fr_1.1fr]">
        <GlassCard className="relative overflow-hidden p-6">
          <div className="absolute inset-0 [background:radial-gradient(circle_at_25%_18%,rgba(255,182,32,0.18),transparent_16rem)]" />
          <div className="relative">
            <EvaAvatar />
            <h2 className="mt-4 text-2xl font-semibold text-white">Sua primeira jornada está pronta.</h2>
            <p className="mt-3 text-sm leading-6 text-slate-300">
              Complete esta etapa para desbloquear sua primeira simulação e receber um plano de evolução personalizado.
            </p>
            <Button asChild className="mt-6 h-12 rounded-[18px]">
              <Link href="/app/quiz">Começar diagnóstico</Link>
            </Button>
          </div>
        </GlassCard>
        <GlassCard className="p-6">
          <div className="flex items-center justify-between">
            <h2 className="text-xl font-semibold text-white">Progresso do onboarding</h2>
            <Badge variant="outline">2/6</Badge>
          </div>
          <Progress value={33} className="mt-4 h-2.5 bg-white/10" />
          <div className="mt-6 grid gap-3">
            {steps.map((step, index) => {
              const done = index < 2;
              const current = index === 2;
              return (
                <div
                  key={step.title}
                  className={cn(
                    "grid gap-3 rounded-[18px] border p-4 sm:grid-cols-[auto_1fr_auto] sm:items-center",
                    current ? "border-[#FFB620]/35 bg-[#FFB620]/10" : "border-white/10 bg-white/[0.035]"
                  )}
                >
                  <span className={cn("grid size-9 place-items-center rounded-full border", done ? "border-[#22C55E]/35 bg-[#22C55E]/10 text-[#86EFAC]" : current ? "border-[#FFB620]/45 bg-[#FFB620]/12 text-[#FFB620]" : "border-slate-600 text-slate-500")}>
                    {done ? <Check className="size-4" /> : index + 1}
                  </span>
                  <div>
                    <p className="font-medium text-white">{step.title}</p>
                    <p className="text-sm text-slate-400">{step.status}</p>
                  </div>
                  <Badge variant="outline">{step.reward}</Badge>
                </div>
              );
            })}
          </div>
        </GlassCard>
      </section>
    </div>
  );
}

export function AchievementsView() {
  const badges = [
    { title: "Compliance Guardião", unlocked: true, description: "Sem infrações críticas nas simulações." },
    { title: "Discovery Pro", unlocked: true, description: "Fez 3+ perguntas antes de preço." },
    { title: "Objeções Sem Pressa", unlocked: false, description: "Aprovar prática avançada de objeções." },
    { title: "Especialista MobiMedical", unlocked: false, description: "Concluir certificação completa." },
    { title: "CRM 100%", unlocked: false, description: "Registrar todos os campos obrigatórios por 7 dias." },
    { title: "Leads Quentes", unlocked: false, description: "Chegar ao Nível 4 com compliance em dia." },
  ];

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Conquistas"
        title="Badges que mostram evolução real"
        description="Gamificação profissional: conquistas desbloqueiam confiança, certificação e leads melhores."
      />
      <div className="grid gap-5 md:grid-cols-2 xl:grid-cols-3">
        {badges.map((badge) => (
          <GlassCard key={badge.title} className={cn("p-6", !badge.unlocked && "opacity-72")}>
            <div className={cn("grid size-14 place-items-center rounded-[20px] border", badge.unlocked ? "border-[#FFB620]/35 bg-[#FFB620]/12 text-[#FFB620]" : "border-slate-600 bg-white/[0.025] text-slate-500")}>
              {badge.unlocked ? <Award className="size-7" /> : <Lock className="size-6" />}
            </div>
            <h2 className="mt-5 text-xl font-semibold text-white">{badge.title}</h2>
            <p className="mt-2 text-sm leading-6 text-slate-400">{badge.description}</p>
            <Badge className="mt-5" variant={badge.unlocked ? "default" : "outline"}>{badge.unlocked ? "Desbloqueada" : "Bloqueada"}</Badge>
          </GlassCard>
        ))}
      </div>
    </div>
  );
}

export function ModuleView({ moduleId }: { moduleId: string }) {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const router = useRouter();
  const trainingModule = data.trainingModules.find((item) => item.slug === moduleId || item.id === moduleId);
  const [step, setStep] = useState(0);
  const [selectedAnswer, setSelectedAnswer] = useState<number | null>(null);
  const [feedback, setFeedback] = useState("");
  const [completing, setCompleting] = useState(false);
  const [savingLesson, setSavingLesson] = useState(false);
  const [questionAttempts, setQuestionAttempts] = useState<Record<number, number>>({});
  if (!trainingModule) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Modulo" title="Modulo indisponivel" description="Este conteudo ainda nao foi publicado no banco da Academy." />
        <GlassCard>
          <Button asChild className="rounded-2xl"><Link href="/app/training">Voltar para aprendizado</Link></Button>
        </GlassCard>
      </div>
    );
  }
  const activeModule = trainingModule;
  const isProductModule = trainingModule.slug === "produto-mobimedical";
  const isComplianceModule = trainingModule.slug === "compliance-limites";
  const checkpoint = moduleCheckpoints[trainingModule.slug] ?? moduleCheckpoints["venda-consultiva"];
  const spinBenefitExpectedStep: ModuleStep[] = trainingModule.slug === "spin-selling" ? [{
    type: "question",
    title: "O que é Benefício esperado?",
    body: "Depois de entender a situação, a dor e o impacto, esta etapa ajuda o cliente a dizer qual resultado positivo quer alcançar. Só então a proposta e o preço fazem sentido.",
    options: [
      "Ajudar o cliente a reconhecer o resultado positivo que busca antes da proposta e do preço.",
      "Apresentar o preço logo depois da primeira pergunta.",
      "Prometer que a solução resolve qualquer situação.",
      "Encerrar a conversa sem combinar um próximo passo.",
    ],
    correctIndex: 0,
    success: "Perfeito. Agora transforme o benefício em uma pergunta: se isso reduzisse faltas inesperadas, o que mudaria na escala da operação?",
    retry: "Pense no resultado desejado pelo cliente. Benefício esperado não é preço nem promessa: é o ganho que ele reconhece ao resolver a dor.",
  }] : [];
  const guidedSteps: ModuleStep[] = [
    {
      type: "intro" as const,
      title: isComplianceModule ? "Vamos por partes." : `Vamos entender: ${trainingModule.title}`,
      body: isComplianceModule
        ? "Nesta etapa, você vai aprender o que não pode prometer na venda. Isso protege você, a MobiMedical e o cliente."
        : "Antes de vender, você precisa entender o que está oferecendo. Vou te mostrar uma ideia por vez.",
      example: "Leia com calma. Quando fizer sentido, clique em continuar.",
    },
    ...trainingModule.lessons.map((lesson) => ({
      type: "content" as const,
      title: lesson.title,
      body: lesson.content,
      videoEmbedUrl: lesson.videoEmbedUrl,
      lessonId: lesson.id,
      example: isProductModule
        ? "Pense em como explicaria isso para um cliente que nunca ouviu falar da MobiMedical."
        : isComplianceModule
          ? "Sempre prefira linguagem segura e evite promessas absolutas."
          : "Use essa ideia em uma conversa comercial simples.",
    })),
    {
      type: "question" as const,
      title: checkpoint.title,
      body: checkpoint.body,
      options: checkpoint.options,
      correctIndex: checkpoint.correctIndex,
      success: checkpoint.success,
      retry: checkpoint.retry,
    },
    ...spinBenefitExpectedStep,
    {
      type: "practice" as const,
      title: "Agora pratique com suas palavras.",
      body: checkpoint.practiceBody || trainingModule.exercise,
      example: checkpoint.practiceExample,
    },
    {
      type: "summary" as const,
      title: "Resumo antes de seguir",
      body: "Você avançou nesta etapa. Guarde estes três pontos principais.",
      bullets: checkpoint.summaryBullets,
    },
  ];
  const current = guidedSteps[step];
  const progress = Math.round(((step + 1) / guidedSteps.length) * 100);

  async function nextStep() {
    if (current.type === "question") {
      if (selectedAnswer == null) {
        setFeedback("Escolha uma resposta para continuar.");
        return;
      }
      if (selectedAnswer !== current.correctIndex) {
        const attempts = questionAttempts[step] ?? 0;
        setQuestionAttempts((state) => ({
          ...state,
          [step]: attempts + 1,
        }));
        if (attempts < 1) {
          setFeedback(current.retry ?? "Vamos revisar de forma mais simples antes de seguir.");
          return;
        }
        setFeedback("Você já revisou esse ponto. Vamos consolidar no resumo para seguir.");
      } else {
        setFeedback(current.success);
      }
      setTimeout(() => {
        setFeedback("");
        setSelectedAnswer(null);
        setStep((value) => Math.min(value + 1, guidedSteps.length - 1));
      }, 650);
      return;
    }

    if (current.type === "content" && current.lessonId) {
      setSavingLesson(true);
      try {
        const response = await fetch(
          `/api/training/modules/${encodeURIComponent(activeModule.slug)}/lessons/${encodeURIComponent(current.lessonId)}/watched`,
          { method: "POST" }
        );
        const payload = await response.json().catch(() => ({}));
        if (!response.ok) {
          setFeedback(typeof payload.error === "string" ? payload.error : "Não foi possível registrar esta aula.");
          return;
        }
      } catch {
        setFeedback("Não foi possível registrar esta aula. Verifique sua conexão e tente novamente.");
        return;
      } finally {
        setSavingLesson(false);
      }
    }

    setFeedback("");
    setSelectedAnswer(null);
    setStep((value) => Math.min(value + 1, guidedSteps.length - 1));
  }

  function previousStep() {
    setFeedback("");
    setSelectedAnswer(null);
    setStep((value) => Math.max(value - 1, 0));
  }

  async function completeModule() {
    setCompleting(true);
    setFeedback("");
    try {
      const response = await fetch(`/api/training/modules/${encodeURIComponent(activeModule.slug)}/complete`, {
        method: "POST",
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) {
        setFeedback(typeof payload.error === "string" ? payload.error : "Não foi possível concluir este módulo.");
        return;
      }
      router.push(isComplianceModule ? "/app/simulations/restaurante" : "/app/training");
      router.refresh();
    } finally {
      setCompleting(false);
    }
  }

  return (
    <div className="mx-auto grid max-w-6xl gap-5">
      <div className="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <p className="text-xs font-semibold uppercase tracking-[0.18em] text-[#FFB620]">Módulo {trainingModule.order}</p>
          <h1 className="mt-2 text-2xl font-semibold text-white sm:text-3xl">{trainingModule.title}</h1>
        </div>
        <Button asChild variant="outline" className="rounded-2xl border-white/10 bg-white/[0.035]">
          <Link href="/app/training">Sair</Link>
        </Button>
      </div>

      <section className="grid gap-5 xl:grid-cols-[1fr_280px]">
        <GlassCard className="min-h-[560px] p-5 sm:p-8">
          <div className="mb-8">
            <div className="mb-3 flex items-center justify-between text-sm text-slate-400">
              <span>Passo {step + 1} de {guidedSteps.length}</span>
              <span>{progress}%</span>
            </div>
            <Progress value={progress} className="h-2.5 bg-white/10" />
          </div>

          <div className="mx-auto flex max-w-3xl flex-col">
            <Badge className="w-fit border-[#FFB620]/25 bg-[#FFB620]/10 text-[#FFCF70]" variant="outline">
              {current.type === "question" ? "Pergunta rápida" : current.type === "practice" ? "Mini prática" : current.type === "summary" ? "Resumo" : "Aprendizado guiado"}
            </Badge>
            <h2 className="mt-5 text-balance text-3xl font-semibold text-white sm:text-4xl">{current.title}</h2>
            <p className="mt-5 text-lg leading-8 text-slate-200"><GlossaryText>{current.body}</GlossaryText></p>
            <GlossaryHint className="mt-3" />

            {"example" in current && current.example ? (
              <div className="mt-6 rounded-[22px] border border-[#FFB620]/18 bg-[#FFB620]/7 p-4 text-base leading-7 text-slate-200">
                <span className="font-semibold text-[#FFB620]">Exemplo: </span>
                <GlossaryText>{current.example}</GlossaryText>
              </div>
            ) : null}

            {"videoEmbedUrl" in current && current.videoEmbedUrl ? (
              <div className="mt-7">
                <VideoEmbedCard title={current.title} url={current.videoEmbedUrl} />
              </div>
            ) : null}

            {"options" in current && Array.isArray(current.options) ? (
              <div className="mt-7 grid gap-3">
                {current.options.map((option, index) => (
                  <button
                    key={option}
                    type="button"
                    onClick={() => {
                      setSelectedAnswer(index);
                      setFeedback("");
                    }}
                    className={cn(
                      "rounded-[20px] border p-4 text-left text-base leading-7 transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#FFB620]",
                      selectedAnswer === index
                        ? "border-[#FFB620]/55 bg-[#FFB620]/12 text-white"
                        : "border-white/10 bg-white/[0.035] text-slate-300 hover:bg-white/[0.06]"
                    )}
                  >
                    {String.fromCharCode(65 + index)}) <GlossaryText interactive={false}>{option}</GlossaryText>
                  </button>
                ))}
              </div>
            ) : null}

            {"bullets" in current && Array.isArray(current.bullets) ? (
              <div className="mt-7 grid gap-3">
                {current.bullets.map((bullet) => (
                  <div key={bullet} className="flex items-start gap-3 rounded-[18px] border border-white/10 bg-white/[0.035] p-4 text-base leading-7 text-slate-200">
                    <CheckCircle2 className="mt-1 size-5 shrink-0 text-[#22C55E]" />
                    <GlossaryText>{bullet}</GlossaryText>
                  </div>
                ))}
              </div>
            ) : null}

            {feedback ? (
              <div className={cn(
                "mt-6 rounded-[20px] border p-4 text-base leading-7",
                feedback.includes("Perfeito") || feedback.includes("Boa")
                  ? "border-[#22C55E]/25 bg-[#22C55E]/10 text-[#BBF7D0]"
                  : "border-[#F59E0B]/25 bg-[#F59E0B]/10 text-[#FDE68A]"
              )}>
              <GlossaryText>{feedback}</GlossaryText>
              </div>
            ) : null}

            <div className="mt-10 flex flex-col-reverse gap-3 sm:flex-row sm:justify-between">
              <Button variant="outline" className="h-12 rounded-[18px]" disabled={step === 0} onClick={previousStep}>
                Voltar
              </Button>
              {step === guidedSteps.length - 1 ? (
                <Button className="h-12 rounded-[18px]" onClick={completeModule} disabled={completing}>
                  {completing ? "Liberando..." : "Concluir e liberar próxima etapa"} <ArrowRight className="size-4" />
                </Button>
              ) : (
                <Button className="h-12 rounded-[18px]" onClick={() => void nextStep()} disabled={savingLesson}>
                  {savingLesson ? "Registrando aula..." : current.type === "question" ? "Confirmar resposta" : "Entendi, continuar"}
                </Button>
              )}
            </div>
          </div>
        </GlassCard>

        <GlassCard className="hidden h-fit p-5 xl:block">
          <h2 className="text-lg font-semibold text-white">Seu progresso</h2>
          <p className="mt-2 text-sm leading-6 text-slate-400">
            Uma ideia por vez. Se errar, a EVA explica de novo antes de seguir.
          </p>
          <div className="mt-5 grid gap-2">
            {guidedSteps.map((item, index) => (
              <div key={`${item.title}-${index}`} className="flex items-center gap-3 rounded-2xl border border-white/10 bg-white/[0.03] p-3">
                <span className={cn("grid size-7 place-items-center rounded-full text-xs", index <= step ? "bg-[#FFB620] text-[#081020]" : "bg-white/[0.06] text-slate-500")}>
                  {index + 1}
                </span>
                <span className="line-clamp-1 text-sm text-slate-300">{item.title}</span>
              </div>
            ))}
          </div>
        </GlassCard>
      </section>
    </div>
  );
}

export function QuizView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const questions = data.quizQuestions;
  const [index, setIndex] = useState(0);
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [submitted, setSubmitted] = useState(false);
  const question = questions[index];
  const result = useMemo(() => (submitted ? evaluateQuiz(answers, questions) : null), [answers, submitted, questions]);
  const errorQuestions = useMemo(
    () => result ? questions.filter((item) => result.errors.includes(item.question)) : [],
    [questions, result]
  );
  const recommendedModules = useMemo(() => {
    const modules = new Map<string, { slug: string; title: string; count: number }>();
    for (const item of errorQuestions) {
      const learningModule = getLearningModuleForQuizBlock(item.block);
      if (!learningModule) continue;
      const current = modules.get(learningModule.slug) ?? { ...learningModule, count: 0 };
      current.count += 1;
      modules.set(learningModule.slug, current);
    }
    return [...modules.values()].sort((first, second) => second.count - first.count);
  }, [errorQuestions]);

  async function submitAttempt() {
    await fetch("/api/quiz/attempts", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ answers }),
    });
    setSubmitted(true);
  }

  if (!question) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Prova de evolução" title="Teste seus conhecimentos e melhore seu score" description="As perguntas ainda não foram publicadas no banco da Academy." />
        <GlassCard>
          <Button asChild className="rounded-2xl"><Link href="/app/training">Voltar para aprendizado</Link></Button>
        </GlassCard>
      </div>
    );
  }

  if (result) {
    return (
      <div className="grid gap-6">
        <PageHeader
          eyebrow="Resultado da prova de evolução"
          title={result.passed ? "Você consolidou esta etapa" : "Use seus erros para evoluir"}
          description={result.complianceFailed ? "Erro em Compliance bloqueia leads até o reforço de aprendizado." : "Você pode refazer a prova sempre que quiser melhorar seu domínio e seu score."}
          action={<Button className="rounded-2xl" onClick={() => { setSubmitted(false); setIndex(0); setAnswers({}); }}>Refazer teste</Button>}
        />
        <section className="grid gap-5 lg:grid-cols-[0.7fr_1.3fr]">
          <GlassCard className="flex flex-col items-center justify-center text-center">
            <ProgressRing value={result.percentage} label="resultado" />
            <p className="mt-5 text-xl font-semibold text-white">{result.percentage}%</p>
            <p className="mt-2 text-sm text-slate-400">{result.passed ? "Próximos passos liberados." : "Reforco de aprendizado recomendado."}</p>
          </GlassCard>
          <GlassCard>
            <h2 className="text-xl font-semibold text-white">Relatório por bloco</h2>
            <div className="mt-5 grid gap-4 md:grid-cols-2">
              {Object.entries(result.byBlock).map(([block, data]) => (
                <div key={block} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-4">
                  <div className="flex items-center justify-between">
                    <p className="font-medium text-white">{block}</p>
                    <Badge variant={block === "Compliance" && result.complianceFailed ? "destructive" : "outline"}>
                      {data.correct}/{data.total}
                    </Badge>
                  </div>
                  <Progress value={(data.correct / data.total) * 100} className="mt-3 h-2 bg-white/10" />
                </div>
              ))}
            </div>
          </GlassCard>
        </section>
        {errorQuestions.length ? (
          <GlassCard>
            <div className="flex items-start justify-between gap-3">
              <div>
                <p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#FFB620]">Plano de reforço</p>
                <h2 className="mt-2 text-xl font-semibold text-white">Estude exatamente o que você errou</h2>
                <p className="mt-2 text-sm leading-6 text-slate-400">Cada erro aponta para um módulo. Revise a explicação e volte à prova quando se sentir pronto.</p>
              </div>
              <Target className="size-5 text-[#FFB620]" />
            </div>
            <div className="mt-5 grid gap-3 md:grid-cols-2">
              {recommendedModules.map((module) => (
                <Link key={module.slug} href={`/app/training/${module.slug}`} className="group rounded-[18px] border border-white/10 bg-white/[0.035] p-4 transition hover:border-[#FFB620]/35 hover:bg-[#FFB620]/[0.06]">
                  <div className="flex items-center justify-between gap-3"><p className="font-medium text-white">{module.title}</p><Badge variant="outline">{module.count} erro(s)</Badge></div>
                  <p className="mt-2 text-sm leading-5 text-slate-400">Abra este módulo para revisar o conteúdo e praticar novamente.</p>
                  <span className="mt-3 inline-flex items-center gap-1 text-xs font-semibold text-[#FFCF70]">Estudar agora <ArrowRight className="size-3 transition group-hover:translate-x-1" /></span>
                </Link>
              ))}
            </div>
            <div className="mt-5 grid gap-3">
              {errorQuestions.slice(0, 3).map((item) => <div key={item.id} className="rounded-[18px] border border-white/10 bg-white/[0.02] p-4"><p className="text-sm font-medium text-white"><GlossaryText>{item.question}</GlossaryText></p><p className="mt-2 text-xs leading-5 text-slate-400">Resposta correta: <span className="text-[#BBF7D0]"><GlossaryText>{item.correctAnswer}</GlossaryText></span> · <GlossaryText>{item.explanation}</GlossaryText></p></div>)}
            </div>
          </GlassCard>
        ) : (
          <GlassCard className="border-[#22C55E]/25 bg-[#22C55E]/[0.06]">
            <p className="text-sm leading-6 text-[#BBF7D0]">Você não errou nenhuma questão nesta tentativa. Continue refazendo a prova para manter o conhecimento ativo.</p>
          </GlassCard>
        )}
      </div>
    );
  }

  return (
    <div className="mx-auto grid max-w-4xl gap-6">
      <PageHeader
        eyebrow="Prova de evolução"
        title="Teste seus conhecimentos e melhore seu score"
        description="Uma pergunta por vez para revisar produto, preço, compliance, SPIN, objeções e escrita comercial. Refaça quando quiser aprender mais."
      />
      <GlassCard>
        <div className="mb-5">
          <div className="mb-2 flex items-center justify-between text-sm text-slate-400">
            <span>Pergunta {index + 1} de {questions.length}</span>
            <span>{question.block}</span>
          </div>
          <Progress value={((index + 1) / questions.length) * 100} className="h-2 bg-white/10" />
        </div>
        <h2 className="text-2xl font-semibold text-white"><GlossaryText>{question.question}</GlossaryText></h2>
        <GlossaryHint className="mt-3" />
        <div className="mt-6 grid gap-3">
          {question.options.map((option) => {
            const selected = answers[question.id] === option;
            return (
              <button
                key={option}
                type="button"
                onClick={() => setAnswers((current) => ({ ...current, [question.id]: option }))}
                className={cn(
                  "min-h-14 rounded-[20px] border px-4 py-3 text-left text-sm transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#FFB620]",
                  selected ? "border-[#FFB620]/55 bg-[#FFB620]/12 text-white" : "border-white/10 bg-white/[0.035] text-slate-300 hover:bg-white/[0.06]"
                )}
              >
                <GlossaryText interactive={false}>{option}</GlossaryText>
              </button>
            );
          })}
        </div>
        <div className="mt-6 flex items-center justify-between">
          <Button variant="outline" className="rounded-2xl" disabled={index === 0} onClick={() => setIndex((value) => value - 1)}>Voltar</Button>
          {index === questions.length - 1 ? (
            <Button className="rounded-2xl" disabled={!answers[question.id]} onClick={submitAttempt}>Ver resultado</Button>
          ) : (
            <Button className="rounded-2xl" disabled={!answers[question.id]} onClick={() => setIndex((value) => value + 1)}>Próxima</Button>
          )}
        </div>
      </GlassCard>
    </div>
  );
}

export function FlashcardsView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const productPrices = data.productPrices;
  const [active, setActive] = useState(0);
  const [lives, setLives] = useState(28);
  const [interest, setInterest] = useState("Combo");
  const suggestion = suggestProduct(lives, interest);
  const total = suggestion.category === "B2C" && lives <= 4 ? suggestion.price : suggestion.price * lives;
  const riskyPlan = lives > 4 && suggestion.category === "B2C";

  if (!productPrices.length) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Preco e proposta" title="Tabela indisponivel" description="Os precos oficiais ainda nao foram publicados no banco da Academy." />
      </div>
    );
  }

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Preço e proposta"
        title="Flashcards de preço e mini calculadora"
        description="Treine valores oficiais e evite indicar plano errado antes de entender número de vidas e interesse."
      />
      <section className="grid gap-6 xl:grid-cols-[0.9fr_1.1fr]">
        <GlassCard>
          <div className="flex items-center justify-between gap-4">
            <h2 className="text-xl font-semibold text-white">Flashcard</h2>
            <Badge variant="outline">{active + 1}/{productPrices.length}</Badge>
          </div>
          <div className="mt-6 min-h-[260px] rounded-[24px] border border-[#FFB620]/25 bg-[#FFB620]/10 p-6">
            <p className="text-xs uppercase tracking-[0.18em] text-[#FFB620]">{productPrices[active].category}</p>
            <h3 className="mt-4 text-2xl font-semibold text-white">{productPrices[active].name}</h3>
            <p className="mt-6 text-3xl font-semibold text-[#FFB620]">{productPrices[active].priceLabel}</p>
          </div>
          <div className="mt-5 flex gap-3">
            <Button variant="outline" className="rounded-2xl" onClick={() => setActive((value) => (value === 0 ? productPrices.length - 1 : value - 1))}>Anterior</Button>
            <Button className="rounded-2xl" onClick={() => setActive((value) => (value + 1) % productPrices.length)}>Próximo</Button>
          </div>
        </GlassCard>

        <GlassCard>
          <h2 className="text-xl font-semibold text-white">Calculadora de simulação</h2>
          <div className="mt-5 grid gap-4 sm:grid-cols-2">
            <div className="grid gap-2">
              <Label htmlFor="lives">Número de vidas</Label>
              <Input id="lives" type="number" min={1} value={lives} onChange={(event) => setLives(Number(event.target.value))} className="h-11 rounded-2xl bg-white/[0.055]" />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="interest">Tipo de plano/interesse</Label>
              <Input id="interest" value={interest} onChange={(event) => setInterest(event.target.value)} className="h-11 rounded-2xl bg-white/[0.055]" />
            </div>
          </div>
          <div className="mt-6 rounded-[24px] border border-white/10 bg-white/[0.035] p-5">
            <p className="text-sm text-slate-400">Produto sugerido</p>
            <h3 className="mt-2 text-xl font-semibold text-white">{suggestion.name}</h3>
            <div className="mt-5 grid gap-3 sm:grid-cols-3">
              <div>
                <p className="text-xs text-slate-500">Valor por vida/base</p>
                <p className="text-lg font-semibold text-[#FFB620]">{formatCurrency(suggestion.price)}</p>
              </div>
              <div>
                <p className="text-xs text-slate-500">Total estimado</p>
                <p className="text-lg font-semibold text-white">{formatCurrency(total)}</p>
              </div>
              <div>
                <p className="text-xs text-slate-500">Categoria</p>
                <p className="text-lg font-semibold text-white">{suggestion.category}</p>
              </div>
            </div>
          </div>
          {riskyPlan ? (
            <ComplianceAlert findings={[{
              phrase: "Plano errado",
              matchedText: "Plano errado",
              severity: "attention",
              reason: "Acima de 4 vidas, revise B2B/escala antes de indicar plano B2C.",
              safeResponse: "Para esse número de vidas, faz sentido simular B2B por vida/mês.",
            }]} />
          ) : null}
        </GlassCard>
      </section>
      <GlassCard>
        <h2 className="text-xl font-semibold text-white">Tabela oficial</h2>
        <div className="mt-4 grid gap-3">
          {productPrices.map((price) => <PriceRow key={price.id} price={price} />)}
        </div>
      </GlassCard>
    </div>
  );
}

export function SimulationsView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const simulations = data.simulationScenarios;

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Roleplay com IA"
        title="Simulações que não facilitam a venda"
        description="Treine personas reais com objeções difíceis, bloqueio de preço antes de diagnóstico e compliance em tempo real."
      />
      <div className="grid gap-5 md:grid-cols-2 xl:grid-cols-3">
        {simulations.length === 0 ? (
          <GlassCard className="md:col-span-2 xl:col-span-3">
            <p className="text-sm text-slate-400">Nenhuma simulacao publicada no banco da Academy.</p>
          </GlassCard>
        ) : simulations.map((scenario) => (
          <GlassCard key={scenario.id} className="flex min-h-[280px] flex-col">
            <div className="flex items-start justify-between gap-3">
              <div>
                <Badge variant="outline">{scenario.difficulty}</Badge>
                <h2 className="mt-3 text-xl font-semibold text-white">{scenario.title}</h2>
              </div>
              <Bot className="size-5 text-[#FFB620]" />
            </div>
            <p className="mt-4 text-sm leading-6 text-slate-300">{scenario.context}</p>
            <div className="mt-4 flex flex-wrap gap-2">
              {scenario.targetSkills.map((skill) => <Badge key={skill} variant="outline">{skill}</Badge>)}
            </div>
            <Button asChild className="mt-auto rounded-2xl">
              <Link href={`/app/simulations/${scenario.id}`}>
                Iniciar <PlayCircle className="size-4" />
              </Link>
            </Button>
          </GlassCard>
        ))}
      </div>
    </div>
  );
}

export function SimulationDetailView({ simulationId }: { simulationId: string }) {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const scenario = data.simulationScenarios.find((item) => item.id === simulationId);
  const [messages, setMessages] = useState<ChatMessage[]>([]);
  const [input, setInput] = useState("");
  const [loading, setLoading] = useState(false);
  const [report, setReport] = useState<EvaluationReport | null>(null);
  const [simulationSessionId, setSimulationSessionId] = useState<string | null>(null);
  const [chatError, setChatError] = useState("");
  const [reportError, setReportError] = useState("");
  const [finishing, setFinishing] = useState(false);
  const [sessions, setSessions] = useState<SimulationSessionSummary[]>([]);
  const [historyLoading, setHistoryLoading] = useState(true);
  const [historyError, setHistoryError] = useState("");
  const [creatingSession, setCreatingSession] = useState(false);
  const restoredSessionRef = useRef(false);
  const currentSimulationId = scenario?.id;
  const sellerText = messages.filter((item) => item.role === "user").map((item) => item.text).join("\n");
  const diagnostics = (sellerText.match(/\?/g) ?? []).length;
  const findings = detectComplianceRisks(input || sellerText);
  const priceUnlocked = diagnostics >= 3;

  const restoreSession = useCallback((storedSession: SimulationSessionSummary) => {
    const storedMessages = storedSession.messages.filter((message, index) => !(
      index === 0
      && message.role === "assistant"
      && message.text === scenario?.openingMessage
    ));
    setSimulationSessionId(storedSession.id);
    setMessages(storedMessages);
    setReport(storedSession.report ?? null);
    setChatError("");
    setReportError("");
  }, [scenario?.openingMessage]);

  const loadSessions = useCallback(async (restoreLatest = false) => {
    if (!currentSimulationId) return;
    setHistoryLoading(true);
    setHistoryError("");
    try {
      const response = await fetch(`/api/simulations/sessions?simulationId=${encodeURIComponent(currentSimulationId)}`);
      const payload = await response.json().catch(() => ({}));
      if (!response.ok || !Array.isArray(payload.sessions)) {
        setHistoryError("Não foi possível carregar o histórico de simulações.");
        return;
      }
      const nextSessions = payload.sessions as SimulationSessionSummary[];
      setSessions(nextSessions);
      if (restoreLatest && !restoredSessionRef.current) {
        const resumable = nextSessions.find((storedSession) => storedSession.status !== "finished");
        if (resumable) restoreSession(resumable);
        restoredSessionRef.current = true;
      }
    } catch {
      setHistoryError("Não foi possível carregar o histórico de simulações.");
    } finally {
      setHistoryLoading(false);
    }
  }, [currentSimulationId, restoreSession]);

  useEffect(() => {
    if (!currentSimulationId) return;
    restoredSessionRef.current = false;
    const timer = window.setTimeout(() => void loadSessions(true), 0);
    return () => window.clearTimeout(timer);
  }, [currentSimulationId, loadSessions]);

  if (!scenario) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Simulacao IA" title="Simulacao indisponivel" description="Este cenario ainda nao foi publicado no banco da Academy." />
        <GlassCard>
          <Button asChild className="rounded-2xl"><Link href="/app/simulations">Voltar para simulacoes</Link></Button>
        </GlassCard>
      </div>
    );
  }
  const activeScenario = scenario;
  const activeSession = sessions.find((storedSession) => storedSession.id === simulationSessionId);
  const activeSessionFinished = activeSession?.status === "finished" || Boolean(report);
  const visibleMessages: ChatMessage[] = [
    { id: "opening", role: "assistant", text: activeScenario.openingMessage },
    ...messages,
  ];

  async function sendMessage() {
    if (!input.trim()) return;
    const userMessage: ChatMessage = { id: crypto.randomUUID(), role: "user", text: input.trim() };
    setMessages((current) => [...current, userMessage]);
    setInput("");
    setChatError("");
    setLoading(true);
    try {
      const response = await fetch("/api/ai/simulate-client", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          simulationId: activeScenario.id,
          sessionId: simulationSessionId ?? undefined,
          messages: [...visibleMessages, userMessage].map((message) => ({
            id: message.id,
            role: message.role,
            parts: [{ type: "text", text: message.text }],
          })),
        }),
      });
      const storedSessionId = response.headers.get("x-simulation-session-id");
      if (storedSessionId) setSimulationSessionId(storedSessionId);
      const text = await response.text();
      if (!response.ok || isTechnicalAiFailure(text)) {
        setChatError(getAiErrorMessage(response.status, text));
        return;
      }
      setMessages((current) => [...current, { id: crypto.randomUUID(), role: "assistant", text }]);
    } catch {
      setChatError(getAiErrorMessage());
    } finally {
      setLoading(false);
      void loadSessions(false);
    }
  }

  async function startNewSimulation() {
    setCreatingSession(true);
    setChatError("");
    setReportError("");
    try {
      const response = await fetch("/api/simulations/sessions", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ simulationId: activeScenario.id }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok || !payload.session) {
        setChatError(typeof payload.error === "string" ? payload.error : "Não foi possível iniciar uma nova simulação.");
        return;
      }
      const nextSession = payload.session as SimulationSessionSummary;
      setSessions((current) => [nextSession, ...current.filter((storedSession) => storedSession.id !== nextSession.id)]);
      restoreSession(nextSession);
      restoredSessionRef.current = true;
    } catch {
      setChatError("Não foi possível iniciar uma nova simulação.");
    } finally {
      setCreatingSession(false);
    }
  }

  async function finishSimulation() {
    setReportError("");
    setFinishing(true);
    const transcript = visibleMessages.map((message) => `${message.role === "user" ? "Vendedor" : "Cliente"}: ${message.text}`).join("\n");
    try {
      const response = await fetch("/api/ai/evaluate-simulation", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ transcript, sessionId: simulationSessionId ?? undefined }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) {
        setReportError(getAiErrorMessage(response.status, typeof payload.error === "string" ? payload.error : undefined));
        return;
      }
      setReport(payload as EvaluationReport);
      void loadSessions(false);
    } catch {
      setReportError(getAiErrorMessage());
    } finally {
      setFinishing(false);
    }
  }

  return (
    <div className="grid min-w-0 gap-6">
      <PageHeader
        eyebrow="Simulação IA"
        title={activeScenario.title}
        description={activeSessionFinished ? "Sessão finalizada. Revise a conversa e a análise ou inicie uma nova tentativa." : "Diagnostique antes de preço. A IA vai resistir, pedir promessa indevida e testar clareza."}
        action={
          <div className="flex flex-wrap items-center gap-2">
            <Button variant="outline" className="rounded-2xl border-white/10 bg-white/[0.035]" onClick={startNewSimulation} disabled={creatingSession}>
              <Plus className="size-4" /> {creatingSession ? "Iniciando..." : "Nova simulação"}
            </Button>
            <Button className="rounded-2xl" onClick={finishSimulation} disabled={finishing || activeSessionFinished || !simulationSessionId}>
              {finishing ? "Avaliando..." : "Finalizar simulação"}
            </Button>
          </div>
        }
      />
      <section className="grid min-w-0 gap-6 xl:grid-cols-[0.75fr_1.4fr_0.85fr]">
        <GlassCard className="order-2 min-w-0 xl:order-1">
          <h2 className="text-lg font-semibold text-white">Persona</h2>
          <p className="mt-3 text-sm leading-6 text-slate-300">{activeScenario.persona}</p>
          <div className="mt-5 grid gap-3 text-sm">
            <div className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span className="text-slate-500">Contexto</span><p className="mt-1 text-slate-200">{activeScenario.context}</p></div>
            <div className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span className="text-slate-500">Dor</span><p className="mt-1 text-slate-200">{activeScenario.pain}</p></div>
            <div className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span className="text-slate-500">Estado</span><p className="mt-1 text-slate-200">{activeScenario.transactionalState}</p></div>
          </div>
        </GlassCard>

        <GlassCard className="order-1 flex min-h-[500px] min-w-0 flex-col p-0 sm:min-h-[620px] xl:order-2 xl:min-h-[680px]">
          <div className="border-b border-white/10 p-4">
            <h2 className="font-semibold text-white">Chat com cliente simulado</h2>
            <p className="text-sm text-slate-400">Preço fica bloqueado até 3 perguntas de diagnóstico.</p>
          </div>
          <Conversation className="min-h-0 flex-1">
            <ConversationContent>
              {visibleMessages.map((message) => (
                <Message key={message.id} from={message.role}>
                  <MessageContent className={message.role === "assistant" ? "rounded-[20px] border border-white/10 bg-white/[0.04] p-4" : ""}>
                    <MessageResponse>{message.text}</MessageResponse>
                  </MessageContent>
                </Message>
              ))}
              {loading ? <p className="text-sm text-slate-400">Cliente está pensando...</p> : null}
              {chatError ? <p role="alert" className="mx-4 mb-4 rounded-xl border border-[#F59E0B]/35 bg-[#F59E0B]/10 p-3 text-sm text-[#FDE68A]">{chatError}</p> : null}
            </ConversationContent>
            <ConversationScrollButton />
          </Conversation>
          <div className="border-t border-white/10 p-4">
            <div className="flex min-w-0 gap-2">
              <Textarea
                value={input}
                onChange={(event) => setInput(event.target.value)}
                placeholder="Digite sua resposta consultiva..."
                className="min-h-12 rounded-2xl bg-white/[0.055]"
                disabled={activeSessionFinished}
              />
              <Button size="icon-lg" className="h-auto rounded-2xl" onClick={sendMessage} disabled={loading || !input.trim() || activeSessionFinished} aria-label="Enviar mensagem">
                <Send className="size-4" />
              </Button>
            </div>
          </div>
        </GlassCard>

        <div className="order-3 grid min-w-0 gap-4">
          <GlassCard>
            <EvaCoach message="Observe o contexto, a dor e o impacto antes de falar de preço." />
            <h2 className="mt-4 text-lg font-semibold text-white">Painel do vendedor</h2>
            <div className="mt-4 grid gap-3">
              <div className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                <span className="text-sm text-slate-300">Perguntas SPIN</span>
                <Badge variant={diagnostics >= 3 ? "default" : "outline"}>{diagnostics}/3</Badge>
              </div>
              <div className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                <span className="text-sm text-slate-300">Preço</span>
                <Badge variant={priceUnlocked ? "default" : "destructive"}>{priceUnlocked ? "liberado" : "bloqueado"}</Badge>
              </div>
              {["Situação", "Problema", "Implicação", "Benefício esperado"].map((item, idx) => (
                <div key={item} className="flex items-center gap-2 text-sm text-slate-300">
                  {diagnostics > idx ? <CheckCircle2 className="size-4 text-[#22C55E]" /> : <Target className="size-4 text-slate-500" />}
                  {item}
                </div>
              ))}
            </div>
          </GlassCard>
          <ComplianceAlert findings={findings} />
          <AIInsightCard title="Sugestão discreta" body="Pergunte sobre vidas, turnos, impacto operacional e decisão antes de apresentar valor." />
        </div>
      </section>

      {report ? (
        <GlassCard>
          <div className="flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
            <div>
              <Badge variant={report.aprovado ? "default" : "destructive"}>{report.aprovado ? "Aprovado" : "Reprovado"}</Badge>
              <h2 className="mt-3 text-2xl font-semibold text-white">Score {report.score_total} • {report.nivel}</h2>
              <p className="mt-2 text-sm leading-6 text-slate-300">{report.feedback_para_o_vendedor}</p>
            </div>
            <Button asChild variant="outline" className="rounded-2xl">
              <Link href={`/app/simulations/${activeScenario.id}/report`}>Abrir relatório</Link>
            </Button>
          </div>
          <div className="mt-6 grid gap-6 lg:grid-cols-2">
            <ScoreBreakdown report={report} />
            <EvaluationRadar report={report} />
          </div>
        </GlassCard>
      ) : null}
      <GlassCard className="min-w-0 p-5 sm:p-6">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <div>
            <div className="flex items-center gap-2 text-[#FFB620]"><History className="size-4" /><span className="text-xs font-semibold uppercase tracking-[0.16em]">Histórico</span></div>
            <h2 className="mt-2 text-xl font-semibold text-white">Suas tentativas nesta simulação</h2>
            <p className="mt-1 text-sm text-slate-400">Retome uma conversa em andamento ou reveja o que você escreveu e a análise recebida.</p>
          </div>
          <Button size="icon" variant="outline" className="rounded-xl border-white/10 bg-white/[0.035]" onClick={() => void loadSessions(false)} disabled={historyLoading} aria-label="Atualizar histórico">
            <RotateCcw className="size-4" />
          </Button>
        </div>
        {historyError ? <p role="alert" className="mt-5 rounded-xl border border-[#F59E0B]/35 bg-[#F59E0B]/10 p-3 text-sm text-[#FDE68A]">{historyError}</p> : null}
        {historyLoading ? <p className="mt-5 text-sm text-slate-400">Carregando suas tentativas...</p> : null}
        {!historyLoading && !historyError && sessions.length === 0 ? (
          <p className="mt-5 rounded-xl border border-dashed border-white/10 bg-white/[0.025] p-4 text-sm text-slate-400">Você ainda não iniciou uma tentativa. Clique em “Nova simulação” ou envie sua primeira resposta para começar.</p>
        ) : null}
        {!historyLoading && sessions.length > 0 ? (
          <div className="mt-5 grid gap-3">
            {sessions.map((storedSession) => {
              const lastMessage = storedSession.messages.at(-1);
              const isCurrent = storedSession.id === simulationSessionId;
              const finished = storedSession.status === "finished";
              return (
                <div key={storedSession.id} className={cn("flex min-w-0 flex-col gap-4 rounded-[18px] border p-4 sm:flex-row sm:items-center sm:justify-between", isCurrent ? "border-[#FFB620]/35 bg-[#FFB620]/8" : "border-white/10 bg-white/[0.035]")}>
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-2"><Badge variant={finished ? "outline" : "default"}>{finished ? "Finalizada" : "Em andamento"}</Badge><span className="text-xs text-slate-500">{new Date(storedSession.startedAt).toLocaleDateString("pt-BR")}</span></div>
                    <p className="mt-2 text-sm font-medium text-white">{storedSession.messages.filter((message) => message.role === "user").length} resposta(s) enviadas</p>
                    <p className="mt-1 max-w-full truncate text-sm text-slate-400">{lastMessage?.text ?? "Aguardando sua primeira resposta."}</p>
                    {storedSession.report ? <p className="mt-2 text-xs text-[#FFCF70]">Análise salva: score {storedSession.report.score_total}.</p> : null}
                  </div>
                  <Button variant="outline" className="shrink-0 rounded-xl border-white/10 bg-white/[0.035]" onClick={() => { restoreSession(storedSession); restoredSessionRef.current = true; }}>
                    {finished ? "Rever conversa" : "Continuar"}
                  </Button>
                </div>
              );
            })}
          </div>
        ) : null}
      </GlassCard>
      {reportError ? <p role="alert" className="rounded-2xl border border-[#F59E0B]/35 bg-[#F59E0B]/10 p-4 text-sm text-[#FDE68A]">{reportError}</p> : null}
    </div>
  );
}

export function SimulationReportView({ simulationId }: { simulationId: string }) {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const scenario = data.simulationScenarios.find((item) => item.id === simulationId);
  const evaluations = data.simulationEvaluations.filter((item) => item.simulationId === simulationId);
  const latest = evaluations[0];

  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Relatório de simulação" title={scenario?.title ?? latest?.simulationTitle ?? "Simulação"} description="Avaliações salvas pela IA com score estruturado, compliance, pontos fortes e próxima ação." />
      {!latest ? (
        <GlassCard>
          <div className="rounded-[22px] border border-dashed border-white/10 bg-white/[0.025] p-6 text-sm text-slate-400">
            Nenhuma avaliação persistida para esta simulação ainda. Finalize uma conversa para gerar o relatório real.
          </div>
        </GlassCard>
      ) : (
        <>
          <GlassCard>
            <div className="flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
              <div>
                <Badge variant={latest.approved ? "default" : "destructive"}>{latest.approved ? "Aprovado" : "Reprovado"}</Badge>
                <h2 className="mt-3 text-2xl font-semibold text-white">Score {latest.scoreTotal} - {latest.levelDetected}</h2>
                <p className="mt-2 text-sm leading-6 text-slate-300">{latest.report.feedback_para_o_vendedor}</p>
              </div>
              <Badge variant="outline">{new Date(latest.createdAt).toLocaleDateString("pt-BR")}</Badge>
            </div>
            <div className="mt-6 grid gap-6 lg:grid-cols-2">
              <ScoreBreakdown report={latest.report} />
              <EvaluationRadar report={latest.report} />
            </div>
          </GlassCard>
          <section className="grid gap-6 lg:grid-cols-3">
            <GlassCard>
              <h2 className="text-lg font-semibold text-white">Pontos fortes</h2>
              <div className="mt-4 grid gap-3">
                {latest.report.pontos_fortes.length ? latest.report.pontos_fortes.map((item) => (
                  <div key={item} className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{item}</div>
                )) : <p className="text-sm text-slate-400">Sem destaques registrados.</p>}
              </div>
            </GlassCard>
            <GlassCard>
              <h2 className="text-lg font-semibold text-white">A melhorar</h2>
              <div className="mt-4 grid gap-3">
                {latest.report.pontos_a_melhorar.length ? latest.report.pontos_a_melhorar.map((item) => (
                  <div key={item} className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{item}</div>
                )) : <p className="text-sm text-slate-400">Sem melhorias registradas.</p>}
              </div>
            </GlassCard>
            <GlassCard>
              <h2 className="text-lg font-semibold text-white">Compliance</h2>
              <div className="mt-4 grid gap-3">
                {latest.report.violacoes_compliance.length ? latest.report.violacoes_compliance.map((item) => (
                  <div key={item} className="rounded-[16px] border border-[#EF4444]/25 bg-[#EF4444]/10 p-3 text-sm text-[#FCA5A5]">{item}</div>
                )) : <div className="rounded-[16px] border border-[#22C55E]/25 bg-[#22C55E]/10 p-3 text-sm text-[#86EFAC]">Nenhuma violação registrada.</div>}
              </div>
            </GlassCard>
          </section>
        </>
      )}
    </div>
  );
}
export function LeadsView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const access = getLeadAccess(data.seller);
  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Liberacao de leads"
        title="Leads liberados conforme prontidao"
        description="A entrega considera score, compliance, simulacoes aprovadas, CRM e historico de penalidades."
      />
      <LeadAccessCard access={access} />
      <section className="grid gap-4">
        {data.leads.length === 0 ? (
          <GlassCard>
            <p className="text-sm text-slate-400">Nenhum lead atribuido ainda. Quando seu score liberar entrega, os leads reais aparecem aqui.</p>
          </GlassCard>
        ) : data.leads.map((lead) => <LeadCard key={lead.id} lead={lead} />)}
      </section>
    </div>
  );
}

export function LeadDetailView({ leadId }: { leadId: string }) {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const lead = data.leads.find((item) => item.id === leadId);
  if (!lead) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Lead" title="Lead nao encontrado" description="Este lead nao esta atribuido a voce ou ainda nao existe no banco da Academy." />
        <GlassCard><Button asChild className="rounded-2xl"><Link href="/app/leads">Voltar para leads</Link></Button></GlassCard>
      </div>
    );
  }
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow={lead.type} title={`${lead.name} - ${lead.company}`} description={lead.pain} action={<Button asChild className="rounded-2xl"><Link href="/app/crm">Registrar CRM</Link></Button>} />
      <section className="grid gap-6 lg:grid-cols-[0.85fr_1.15fr]">
        <GlassCard>
          <h2 className="text-xl font-semibold text-white">Dados do lead</h2>
          <div className="mt-4 grid gap-3">
            {[
              ["Vidas", lead.livesCount],
              ["Interesse", lead.productInterest],
              ["Urgencia", lead.urgency],
              ["Score", lead.leadScore],
              ["Fonte", lead.source],
              ["Decisor", lead.isDecisionMaker ? "Sim" : "Nao"],
            ].map(([label, value]) => (
              <div key={label} className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                <span className="text-sm text-slate-400">{label}</span>
                <span className="text-sm font-medium text-white">{value}</span>
              </div>
            ))}
          </div>
        </GlassCard>
        <GlassCard>
          <h2 className="text-xl font-semibold text-white">Proxima conducao</h2>
          <p className="mt-3 text-sm leading-6 text-slate-300">{lead.nextStep}</p>
          <div className="mt-5 grid gap-3">
            {ctas.slice(0, 3).map((cta) => (
              <div key={cta} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{cta}</div>
            ))}
          </div>
        </GlassCard>
      </section>
    </div>
  );
}

export function CRMView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const lead = data.leads[0];
  const [record, setRecord] = useState<CrmRecord>({
    leadType: lead?.type ?? "",
    livesCount: lead?.livesCount ?? "",
    mainPain: lead?.pain ?? "",
    indicatedProduct: lead?.productInterest ?? "",
    mainObjection: "",
    presentedPrice: "",
    nextStep: lead?.nextStep ?? "",
    followUpDate: "",
    conversationSummary: "",
  });
  const [crmSaving, setCrmSaving] = useState(false);
  const [crmStatus, setCrmStatus] = useState("");
  const validation = validateCrm(record);

  function update<K extends keyof CrmRecord>(key: K, value: CrmRecord[K]) {
    setRecord((current) => ({ ...current, [key]: value }));
  }

  async function saveCrm() {
    if (!lead || !validation.completed) return;
    setCrmSaving(true);
    setCrmStatus("");
    try {
      const response = await fetch("/api/crm/records", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ leadId: lead.id, record }),
      });
      setCrmStatus(response.ok ? "CRM salvo e vinculado ao lead." : "Nao foi possivel salvar o CRM.");
    } finally {
      setCrmSaving(false);
    }
  }

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="CRM obrigatorio"
        title="Registro que mantem a liberacao de leads"
        description="Sem tipo, vidas, dor, produto, objecao, preco, proximo passo, follow-up e resumo, a prioridade de leads cai."
        action={<Badge variant={validation.completed ? "default" : "destructive"}>{validation.completed ? "Completo" : "Pendente"}</Badge>}
      />
      <section className="grid gap-6 xl:grid-cols-[1.2fr_0.8fr]">
        <GlassCard>
          {!lead ? <div className="mb-5 rounded-2xl border border-dashed border-white/10 bg-white/[0.025] p-4 text-sm text-slate-400">Nenhum lead real selecionado. Preencha manualmente quando houver uma conversa a registrar.</div> : null}
          <div className="grid gap-4 md:grid-cols-2">
            <div className="grid gap-2">
              <Label htmlFor="leadType">Tipo de lead</Label>
              <Input id="leadType" value={record.leadType} onChange={(event) => update("leadType", event.target.value as LeadType)} className="rounded-2xl bg-white/[0.055]" />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="livesCount">Numero de vidas</Label>
              <Input id="livesCount" type="number" value={record.livesCount} onChange={(event) => update("livesCount", Number(event.target.value))} className="rounded-2xl bg-white/[0.055]" />
            </div>
            <div className="grid gap-2 md:col-span-2"><Label htmlFor="mainPain">Dor principal</Label><Input id="mainPain" value={record.mainPain} onChange={(event) => update("mainPain", event.target.value)} className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2"><Label htmlFor="indicatedProduct">Produto indicado</Label><Input id="indicatedProduct" value={record.indicatedProduct} onChange={(event) => update("indicatedProduct", event.target.value)} className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2"><Label htmlFor="presentedPrice">Preco apresentado</Label><Input id="presentedPrice" value={record.presentedPrice} onChange={(event) => update("presentedPrice", event.target.value)} placeholder="Ex.: R$ 49,90 por vida/mes" className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2"><Label htmlFor="mainObjection">Objecao principal</Label><Input id="mainObjection" value={record.mainObjection} onChange={(event) => update("mainObjection", event.target.value)} className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2"><Label htmlFor="followUpDate">Data de follow-up</Label><Input id="followUpDate" type="date" value={record.followUpDate} onChange={(event) => update("followUpDate", event.target.value)} className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2 md:col-span-2"><Label htmlFor="nextStep">Proximo passo</Label><Input id="nextStep" value={record.nextStep} onChange={(event) => update("nextStep", event.target.value)} className="rounded-2xl bg-white/[0.055]" /></div>
            <div className="grid gap-2 md:col-span-2"><Label htmlFor="conversationSummary">Resumo da conversa</Label><Textarea id="conversationSummary" value={record.conversationSummary} onChange={(event) => update("conversationSummary", event.target.value)} className="min-h-32 rounded-2xl bg-white/[0.055]" /></div>
          </div>
          {crmStatus ? <div className="mt-5 rounded-2xl border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{crmStatus}</div> : null}
          <Button className="mt-5 rounded-2xl" disabled={!lead || !validation.completed || crmSaving} onClick={saveCrm}>
            {crmSaving ? "Salvando..." : "Salvar CRM"}
          </Button>
        </GlassCard>
        <div className="grid content-start gap-4">
          <CRMRequiredFields record={record} />
          <AIInsightCard title="Impacto no score" body="CRM incompleto reduz limite diario. CRM completo sustenta liberacao B2B qualificada." />
        </div>
      </section>
    </div>
  );
}

export function ConversationsView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Conversas reais" title="Revisao assistida por IA" description="Cole conversas para detectar risco de compliance, diagnostico fraco, preco incorreto e ausencia de proximo passo." />
      <div className="grid gap-4 md:grid-cols-2">
        {data.leads.length === 0 ? (
          <GlassCard><p className="text-sm text-slate-400">Ainda nao ha leads ou conversas reais para revisar. Voce tambem pode abrir a revisao e colar uma conversa manualmente.</p><Button asChild className="mt-5 rounded-2xl"><Link href="/app/conversations/manual/review">Revisar texto</Link></Button></GlassCard>
        ) : data.leads.slice(0, 2).map((lead) => (
          <GlassCard key={lead.id}>
            <Badge variant="outline">{lead.status}</Badge>
            <h2 className="mt-3 text-xl font-semibold text-white">{lead.company}</h2>
            <p className="mt-2 text-sm leading-6 text-slate-400">{lead.pain}</p>
            <Button asChild className="mt-5 rounded-2xl"><Link href={`/app/conversations/${lead.id}/review`}>Revisar conversa</Link></Button>
          </GlassCard>
        ))}
      </div>
    </div>
  );
}

export function ConversationReviewView() {
  const [text, setText] = useState(emptyTranscript);
  const [savingReview, setSavingReview] = useState(false);
  const [reviewSaved, setReviewSaved] = useState("");
  const findings = detectComplianceRisks(text);
  const questionCount = (text.match(/\?/g) ?? []).length;
  const score = Math.max(0, 90 - findings.length * 25 - (questionCount < 3 ? 10 : 0));

  async function analyzeConversation() {
    if (!text.trim()) return;
    setSavingReview(true);
    setReviewSaved("");
    try {
      const response = await fetch("/api/ai/review-conversation", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ conversationText: text }),
      });
      setReviewSaved(response.ok ? "Analise salva no historico do aluno." : "Nao foi possivel salvar a analise.");
    } finally {
      setSavingReview(false);
    }
  }

  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Revisão de conversa" title="Análise de compliance e condução" description="A IA destaca riscos no texto, checa diagnóstico e sugere resposta melhor." />
      <section className="grid gap-6 xl:grid-cols-[1.1fr_0.9fr]">
        <GlassCard>
          <Label htmlFor="conversation">Conversa colada/importada</Label>
          <Textarea id="conversation" value={text} onChange={(event) => setText(event.target.value)} className="mt-3 min-h-[460px] rounded-2xl bg-white/[0.055] leading-6" />
        </GlassCard>
        <div className="grid gap-4">
          <GlassCard>
            <EvaCoach message="Cole a conversa inteira. Eu vou destacar riscos e oportunidades de melhoria." />
            <div className="mt-4 flex items-center justify-between">
              <h2 className="text-xl font-semibold text-white">Score da conversa</h2>
              <Badge variant={score >= 80 ? "default" : "destructive"}>{score}</Badge>
            </div>
            <div className="mt-5 grid gap-3">
              <div className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span>Diagnóstico</span><span>{questionCount >= 3 ? "OK" : "Fraco"}</span></div>
              <div className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span>Compliance</span><span>{findings.length ? "Risco" : "Seguro"}</span></div>
              <div className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><span>Próximo passo</span><span>{/agendar|proposta|simulação|follow/i.test(text) ? "Presente" : "Ausente"}</span></div>
            </div>
          </GlassCard>
          <ComplianceAlert findings={findings} />
          <AIInsightCard title="Resposta melhor" body="Conduza para Adulto-Adulto: reconheça a dúvida, explique limite clínico e peça dados para simular cenário correto." />
          {reviewSaved ? <div className="rounded-2xl border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{reviewSaved}</div> : null}
          <Button className="rounded-2xl" onClick={analyzeConversation} disabled={savingReview || !text.trim()}>
            {savingReview ? "Analisando..." : "Analisar com IA"}
          </Button>
        </div>
      </section>
    </div>
  );
}

export function CertificationView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const requirements = data.certification.requirements;
  const ready = data.certification.ready;
  const steps = ["Teste de produto", "Teste de preços", "Teste de compliance", "Simulação B2C", "Simulação B2B", "Simulação NR-1", "Objeções", "Cliente difícil", "Oratória", "Registro CRM"];

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Certificação"
        title="Especialista MobiMedical"
        description={data.certification.certifiedAt ? `Certificado em ${new Date(data.certification.certifiedAt).toLocaleDateString("pt-BR")}.` : "Certifique domínio de produto, preço, compliance, simulações, comunicação e CRM."}
      />
      <section className="grid gap-6 xl:grid-cols-[0.9fr_1.1fr]">
        <GlassCard>
          <h2 className="text-xl font-semibold text-white">Requisitos</h2>
          <div className="mt-5 grid gap-4">
            {requirements.length === 0 ? (
              <div className="rounded-[20px] border border-dashed border-white/10 bg-white/[0.025] p-5 text-sm text-slate-400">
                Sem dados suficientes ainda. Complete quiz, simulação e CRM para calcular a certificação.
              </div>
            ) : requirements.map(({ key, label, score, minimum, passed, source }) => (
              <div key={key}>
                <div className="mb-2 flex items-center justify-between text-sm">
                  <span className="text-slate-300">{label}</span>
                  <span className={passed ? "text-[#86EFAC]" : "text-[#FCA5A5]"}>{score}% / {minimum}%</span>
                </div>
                <Progress value={score} className="h-2 bg-white/10" />
                <p className="mt-1 text-xs text-slate-500">{source}</p>
              </div>
            ))}
          </div>
        </GlassCard>
        <CertificatePreview ready={ready} />
      </section>
      <GlassCard>
        <h2 className="text-xl font-semibold text-white">Etapas</h2>
        <div className="mt-5 grid gap-3 md:grid-cols-2 xl:grid-cols-5">
          {steps.map((step, index) => (
            <div key={step} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
              <p className="text-xs text-slate-500">Etapa {index + 1}</p>
              <p className="mt-1 text-sm font-medium text-white">{step}</p>
            </div>
          ))}
        </div>
      </GlassCard>
    </div>
  );
}

export function ProfileView() {
  const seller = useSessionSeller();
  const access = getLeadAccess(seller);
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Perfil" title={seller.name} description="Resumo da prontidão comercial, compliance, certificação e preferências do vendedor." />
      <section className="grid gap-6 lg:grid-cols-[0.7fr_1.3fr]">
        <GlassCard className="text-center">
          <div className="mx-auto gold-gradient flex size-24 items-center justify-center rounded-[28px] text-3xl font-black text-[#081020]">
            {seller.name.split(" ").slice(0, 2).map((part) => part[0]).join("")}
          </div>
          <h2 className="mt-5 text-xl font-semibold text-white">{seller.name}</h2>
          <p className="text-sm text-slate-400">{seller.email}</p>
          <div className="mt-4 flex justify-center"><ComplianceBadge status={seller.complianceStatus} /></div>
        </GlassCard>
        <LeadAccessCard access={access} />
      </section>
    </div>
  );
}

export function AdminDashboardView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const overview = data.adminOverview;

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Gestão"
        title="Painel admin"
        description="Acompanhe vendedores, scores, compliance, conteúdo, simulações e liberação de leads."
        action={seller.role === "root_admin" ? <Button asChild className="rounded-2xl"><Link href="/app/admin/root">Command Center</Link></Button> : undefined}
      />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard label="Vendedores ativos" value={overview.activeSellers} helper="Sincronizados do Gestor" icon={<Users className="size-5" />} tone="blue" />
        <MetricCard label="Score medio" value={overview.averageScore} helper="Base real Academy" icon={<BarChart3 className="size-5" />} tone="amber" />
        <MetricCard label="Infracoes" value={overview.complianceEvents} helper="Eventos nao resolvidos" icon={<ShieldAlert className="size-5" />} tone="red" />
        <MetricCard label="Certificados" value={overview.certifiedSellers} helper="Especialistas ativos" icon={<Award className="size-5" />} tone="green" />
      </section>
      <AdminSellersView compact currentSeller={seller} />
    </div>
  );
}

export function AdminSellersView({ compact = false, currentSeller }: { compact?: boolean; currentSeller?: Seller }) {
  const sessionSeller = useSessionSeller();
  const { data } = useAcademyData(sessionSeller);
  const [centralUsers, setCentralUsers] = useState<Array<{ id: string; name: string; email: string; role: string; status: string; products?: Array<{ productId: string; accessLevel: string; modules?: Record<string, unknown> }> }>>([]);
  const [loadingUsers, setLoadingUsers] = useState(false);
  const [adminError, setAdminError] = useState("");
  const [creating, setCreating] = useState(false);
  const sellers = data.sellers.length ? data.sellers : [currentSeller ?? sessionSeller];

  async function loadCentralUsers() {
    setLoadingUsers(true);
    setAdminError("");
    try {
      const response = await fetch("/api/admin/central-users", { cache: "no-store" });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(typeof payload.error === "string" ? payload.error : "Falha ao carregar usuarios centrais.");
      setCentralUsers(Array.isArray(payload.data) ? payload.data : []);
    } catch (error) {
      setAdminError(error instanceof Error ? error.message : "Falha ao carregar usuarios centrais.");
    } finally {
      setLoadingUsers(false);
    }
  }

  async function createCentralUser(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setCreating(true);
    setAdminError("");
    const formData = new FormData(event.currentTarget);
    try {
      const response = await fetch("/api/admin/central-users", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          name: formData.get("name"),
          email: formData.get("email"),
          loginName: formData.get("loginName"),
          password: formData.get("password"),
          role: formData.get("role"),
        }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(typeof payload.error === "string" ? payload.error : "Falha ao criar usuario.");
      event.currentTarget.reset();
      await loadCentralUsers();
    } catch (error) {
      setAdminError(error instanceof Error ? error.message : "Falha ao criar usuario.");
    } finally {
      setCreating(false);
    }
  }

  useEffect(() => {
    if (compact) return;
    const timer = window.setTimeout(() => void loadCentralUsers(), 0);
    return () => window.clearTimeout(timer);
  }, [compact]);

  return (
    <GlassCard>
      <div className="flex items-center justify-between">
        <h2 className="text-xl font-semibold text-white">{compact ? "Vendedores em atenção" : "Vendedores e scores"}</h2>
        <Button asChild variant="outline" className="rounded-2xl"><Link href={compact ? "/app/admin/sellers" : "/app/admin/reports"}>{compact ? "Gerenciar" : "Relatórios"}</Link></Button>
      </div>
      {!compact ? (
        <form onSubmit={createCentralUser} className="mt-5 grid gap-3 rounded-[20px] border border-white/10 bg-white/[0.03] p-4 lg:grid-cols-[1fr_1fr_0.8fr_0.8fr_auto]">
          <Input name="name" required placeholder="Nome" className="rounded-2xl bg-white/[0.055]" />
          <Input name="email" type="email" required placeholder="email@empresa.com" className="rounded-2xl bg-white/[0.055]" />
          <Input name="loginName" placeholder="login" className="rounded-2xl bg-white/[0.055]" />
          <select name="role" defaultValue="seller" className="h-10 rounded-2xl border border-white/10 bg-[#111A28] px-3 text-sm text-white">
            <option value="seller">Seller</option>
            <option value="manager">Manager</option>
            <option value="admin">Admin</option>
            <option value="root_admin">Root Admin</option>
          </select>
          <Input name="password" type="password" required placeholder="Senha inicial" className="rounded-2xl bg-white/[0.055] lg:col-span-2" />
          <Button type="submit" disabled={creating} className="rounded-2xl lg:col-span-3">{creating ? "Criando..." : "Criar no Gestor Central"}</Button>
        </form>
      ) : null}
      {adminError && !compact ? (
        <div className="mt-4 rounded-2xl border border-[#F59E0B]/30 bg-[#F59E0B]/10 p-3 text-sm text-[#FCD34D]" role="status">
          {adminError}
        </div>
      ) : null}
      {centralUsers.length && !compact ? (
        <div className="mt-5 grid gap-3">
          {centralUsers.map((user) => {
            const academyGrant = user.products?.find((product) => product.productId === "yatta_academy");
            return (
              <div key={user.id} className="grid gap-3 rounded-[18px] border border-white/10 bg-white/[0.035] p-4 md:grid-cols-[1fr_auto_auto] md:items-center">
                <div>
                  <p className="font-medium text-white">{user.name}</p>
                  <p className="text-sm text-slate-400">{user.email}</p>
                </div>
                <Badge variant={academyGrant ? "default" : "outline"}>{academyGrant ? "Academy liberado" : "Sem Academy"}</Badge>
                <Badge variant="outline">{user.status}</Badge>
              </div>
            );
          })}
        </div>
      ) : loadingUsers && !compact ? (
        <p className="mt-5 text-sm text-slate-400">Carregando usuarios centrais...</p>
      ) : (
      <div className="mt-5 grid gap-3">
        {sellers.map((seller) => (
          <Link key={seller.id} href={`/app/admin/sellers/${seller.id}`} className="grid gap-3 rounded-[18px] border border-white/10 bg-white/[0.035] p-4 transition hover:bg-white/[0.06] md:grid-cols-[1fr_auto_auto] md:items-center">
            <div>
              <p className="font-medium text-white">{seller.name}</p>
              <p className="text-sm text-slate-400">Nível {seller.currentLevel} • {seller.email}</p>
            </div>
            <ComplianceBadge status={seller.complianceStatus} />
            <Badge variant="outline">Score {seller.scoreTotal}</Badge>
          </Link>
        ))}
      </div>
      )}
    </GlassCard>
  );
}

export function AdminSellerDetailView({ sellerId }: { sellerId: string }) {
  const sessionSeller = useSessionSeller();
  const { data, loading } = useAcademyData(sessionSeller);
  const [detail, setDetail] = useState<AdminStudentDetail | null>(null);
  const [detailLoading, setDetailLoading] = useState(true);
  const [detailError, setDetailError] = useState("");
  const [expandedSimulation, setExpandedSimulation] = useState<string | null>(null);
  const [expandedConversation, setExpandedConversation] = useState<string | null>(null);
  const [resetOpen, setResetOpen] = useState(false);
  const [resetReason, setResetReason] = useState("");
  const [resetting, setResetting] = useState(false);
  const [actionStatus, setActionStatus] = useState("");

  const loadDetail = useCallback(async () => {
    setDetailLoading(true);
    setDetailError("");
    try {
      const response = await fetch(`/api/admin/students/${encodeURIComponent(sellerId)}`, { cache: "no-store" });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok || !payload.data) {
        throw new Error(typeof payload.error === "string" ? payload.error : "Não foi possível carregar o dossiê do aluno.");
      }
      setDetail(payload.data as AdminStudentDetail);
    } catch (error) {
      setDetailError(error instanceof Error ? error.message : "Não foi possível carregar o dossiê do aluno.");
    } finally {
      setDetailLoading(false);
    }
  }, [sellerId]);

  useEffect(() => {
    const timer = window.setTimeout(() => void loadDetail(), 0);
    return () => window.clearTimeout(timer);
  }, [loadDetail]);

  const fallbackSeller = data.sellers.find((item) => item.id === sellerId || item.centralUserId === sellerId)
    ?? (sessionSeller.id === sellerId ? sessionSeller : null);
  const seller = detail?.seller ?? fallbackSeller;
  const canResetScore = sessionSeller.role === "root_admin";

  async function resetScore() {
    if (!seller || resetReason.trim().length < 8) return;
    setResetting(true);
    setActionStatus("");
    try {
      const response = await fetch(`/api/admin/root/students/${seller.id}/reset-score`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ reason: resetReason.trim() }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(typeof payload.error === "string" ? payload.error : "Não foi possível resetar o score.");
      setActionStatus("Score resetado e registrado na auditoria.");
      setResetOpen(false);
      setResetReason("");
      await loadDetail();
    } catch (error) {
      setActionStatus(error instanceof Error ? error.message : "Não foi possível resetar o score.");
    } finally {
      setResetting(false);
    }
  }

  if (!seller && (loading || detailLoading)) {
    return <div className="grid min-h-[360px] place-items-center text-sm text-slate-400">Carregando dossiê do aluno...</div>;
  }

  if (!seller) {
    return (
      <div className="grid gap-6">
        <PageHeader eyebrow="Vendedor" title="Aluno não encontrado" description={detailError || "Este aluno ainda não foi sincronizado no banco da Academy."} />
        <GlassCard><Button asChild className="rounded-2xl"><Link href="/app/admin/sellers">Voltar</Link></Button></GlassCard>
      </div>
    );
  }

  const assignedLeads = data.leads.filter((lead) => lead.assignedTo === seller.id).slice(0, 5);
  const leadAccess = getLeadAccess(seller);
  const watchedLessons = detail?.modules.flatMap((module) => module.lessons).filter((lesson) => lesson.watchedAt).length ?? 0;
  const totalLessons = detail?.modules.flatMap((module) => module.lessons).length ?? 0;

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Dossiê do aluno"
        title={seller.name}
        description="Acompanhe score, aulas assistidas, provas, simulações, conversas e sinais de evolução comercial."
        action={canResetScore ? <Button variant="destructive" className="rounded-2xl" onClick={() => setResetOpen(true)}><RotateCcw className="size-4" /> Resetar score</Button> : undefined}
      />
      {actionStatus ? <div role="status" className="rounded-2xl border border-[#FFB620]/25 bg-[#FFB620]/10 p-3 text-sm text-[#FFCF70]">{actionStatus}</div> : null}
      {detailError && seller ? <div role="alert" className="rounded-2xl border border-[#F59E0B]/30 bg-[#F59E0B]/10 p-3 text-sm text-[#FDE68A]">{detailError}</div> : null}
      <section className="grid gap-6 lg:grid-cols-[0.7fr_1.3fr]">
        <GlassCard>
          <ProgressRing value={seller.scoreTotal} label="score" />
          <div className="mt-5 flex flex-wrap gap-2">
            <ComplianceBadge status={seller.complianceStatus} />
            <Badge variant={leadAccess.status === "blocked" ? "outline" : "default"}>
              {leadAccess.status === "blocked" ? "Não aprovado para leads" : "Aprovado para leads"}
            </Badge>
            <Badge variant={seller.certifiedAt ? "default" : "outline"}>{seller.certifiedAt ? "Certificado" : "Nao certificado"}</Badge>
            <Badge variant={seller.blockedUntil ? "destructive" : "outline"}>{seller.blockedUntil ? "Bloqueado" : "Ativo"}</Badge>
          </div>
          <p className="mt-5 text-sm leading-6 text-slate-400">{seller.email}</p>
        </GlassCard>
        <GlassCard>
          <h2 className="text-xl font-semibold text-white">Resumo operacional</h2>
          <div className="mt-4 grid gap-3 md:grid-cols-2">
            {[
              `Nivel ${seller.currentLevel}`,
              `Limite diario ${seller.dailyLeadLimit}`,
              `CRM ${seller.crmCompletionRate}%`,
              `Simulacoes aprovadas ${seller.simulationsPassed}`,
              `Conversao ${seller.conversionRate}%`,
              `Resposta ${seller.responseRate}%`,
            ].map((item) => (
              <div key={item} className="flex items-center gap-3 rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                <Activity className="size-4 text-[#FFB620]" /> <span className="text-sm text-slate-300">{item}</span>
              </div>
            ))}
          </div>
        </GlassCard>
      </section>

      <section className="grid gap-6 xl:grid-cols-[1.2fr_0.8fr]">
        <GlassCard>
          <div className="flex items-center justify-between gap-3"><div><h2 className="text-lg font-semibold text-white">Aulas assistidas e módulos</h2><p className="mt-1 text-sm text-slate-400">{watchedLessons}/{totalLessons} aulas registradas como assistidas.</p></div><Badge variant="outline">{detail?.modules.filter((module) => module.status === "completed").length ?? 0} concluído(s)</Badge></div>
          {detailLoading ? <p className="mt-5 text-sm text-slate-400">Carregando progresso de aulas...</p> : <div className="mt-5 grid gap-3">{detail?.modules.map((module) => <div key={module.id} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-4"><div className="flex flex-wrap items-center justify-between gap-3"><div><p className="font-medium text-white">{module.title}</p><p className="mt-1 text-xs text-slate-500">{module.lessons.filter((lesson) => lesson.watchedAt).length}/{module.lessons.length} aulas assistidas</p></div><Badge variant={module.status === "completed" ? "default" : "outline"}>{module.status === "completed" ? "Concluído" : `${module.progress}%`}</Badge></div><Progress value={module.progress} className="mt-3 h-2 bg-white/10" /><div className="mt-3 grid gap-2">{module.lessons.map((lesson) => <div key={lesson.id} className="flex min-w-0 items-center justify-between gap-3 text-xs"><span className="truncate text-slate-300">{lesson.title}</span><span className={lesson.watchedAt ? "shrink-0 text-[#86EFAC]" : "shrink-0 text-slate-500"}>{lesson.watchedAt ? "Assistida" : "Pendente"}</span></div>)}</div></div>)}</div>}
        </GlassCard>
        <GlassCard>
          <h2 className="text-lg font-semibold text-white">Provas e histórico de score</h2>
          <div className="mt-4 grid gap-3">
            {detail?.quizAttempts.length ? detail.quizAttempts.map((attempt) => <div key={attempt.id} className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3"><div><p className="text-sm font-medium text-white">Prova de evolução</p><p className="mt-1 text-xs text-slate-500">{new Date(attempt.createdAt).toLocaleDateString("pt-BR")}</p></div><Badge variant={attempt.complianceFailed ? "destructive" : attempt.passed ? "default" : "outline"}>{attempt.score}%</Badge></div>) : <p className="text-sm text-slate-400">Nenhuma prova realizada ainda.</p>}
          </div>
          <div className="mt-5 border-t border-white/10 pt-5"><p className="text-sm font-medium text-white">Eventos que formaram o score</p><div className="mt-3 grid gap-2">{detail?.scoreEvents.length ? detail.scoreEvents.slice(0, 6).map((event) => <div key={event.id} className="flex items-start gap-3 text-xs"><span className={cn("rounded-lg px-2 py-1 font-semibold", event.delta > 0 ? "bg-[#22C55E]/10 text-[#86EFAC]" : event.delta < 0 ? "bg-[#EF4444]/10 text-[#FCA5A5]" : "bg-white/[0.06] text-slate-400")}>{event.delta > 0 ? `+${event.delta}` : event.delta}</span><span className="leading-5 text-slate-300">{event.reason}<span className="block text-slate-500">Score {event.scoreAfter}</span></span></div>) : <p className="text-sm text-slate-400">Ainda não há eventos de score.</p>}</div></div>
          <div className="mt-5 border-t border-white/10 pt-5"><p className="text-sm font-medium text-white">Leads vinculados</p><div className="mt-3 grid gap-2">{assignedLeads.length ? assignedLeads.map((lead) => <Link key={lead.id} href={`/app/leads/${lead.id}`} className="rounded-xl border border-white/10 bg-white/[0.035] p-3 text-sm text-white transition hover:bg-white/[0.06]">{lead.company || lead.name}<span className="ml-2 text-xs text-slate-500">{lead.type}</span></Link>) : <p className="text-sm text-slate-400">Nenhum lead atribuído.</p>}</div></div>
        </GlassCard>
      </section>

      <section className="grid gap-6 xl:grid-cols-2">
        <GlassCard className="min-w-0">
          <h2 className="text-lg font-semibold text-white">Simulações realizadas</h2>
          <p className="mt-1 text-sm text-slate-400">Leia a conversa completa e a avaliação que a IA registrou para cada tentativa.</p>
          <div className="mt-5 grid gap-3">{detail?.simulations.length ? detail.simulations.map((simulation) => <div key={simulation.id} className="min-w-0 rounded-[18px] border border-white/10 bg-white/[0.035] p-4"><button type="button" onClick={() => setExpandedSimulation((current) => current === simulation.id ? null : simulation.id)} className="flex w-full min-w-0 items-start justify-between gap-3 text-left"><div className="min-w-0"><p className="truncate font-medium text-white">{simulation.simulationTitle}</p><p className="mt-1 text-xs text-slate-500">{new Date(simulation.startedAt).toLocaleDateString("pt-BR")} · {simulation.messages.filter((message) => message.role === "user").length} resposta(s) do aluno</p></div><Badge variant={simulation.report?.aprovado ? "default" : simulation.status === "finished" ? "outline" : "destructive"}>{simulation.report ? `${simulation.report.score_total}%` : simulation.status === "finished" ? "Sem análise" : "Em andamento"}</Badge></button>{expandedSimulation === simulation.id ? <div className="mt-4 min-w-0 border-t border-white/10 pt-4"><div className="max-h-80 space-y-3 overflow-y-auto pr-1">{simulation.messages.map((message) => <div key={message.id} className={cn("rounded-xl p-3 text-sm leading-6", message.role === "user" ? "bg-[#FFB620]/10 text-slate-100" : "bg-white/[0.05] text-slate-300")}><p className="mb-1 text-[10px] font-semibold uppercase tracking-[0.12em] text-slate-500">{message.role === "user" ? "Aluno" : "Cliente IA"}</p>{message.text}</div>)}</div>{simulation.report ? <div className="mt-4 rounded-xl border border-[#FFB620]/20 bg-[#FFB620]/[0.06] p-3"><p className="font-medium text-white">Avaliação: {simulation.report.score_total}%</p><p className="mt-1 text-sm leading-5 text-slate-300">{simulation.report.feedback_para_o_vendedor}</p><p className="mt-2 text-xs text-[#FFCF70]">Próxima ação: {simulation.report.proxima_acao}</p></div> : null}</div> : null}</div>) : <p className="text-sm text-slate-400">Nenhuma simulação iniciada ainda.</p>}</div>
        </GlassCard>
        <GlassCard className="min-w-0">
          <h2 className="text-lg font-semibold text-white">Revisões de conversas reais</h2>
          <p className="mt-1 text-sm text-slate-400">Veja o texto enviado pelo aluno e o retorno da análise para orientar a próxima conversa.</p>
          <div className="mt-5 grid gap-3">{detail?.conversations.length ? detail.conversations.map((conversation) => <div key={conversation.id} className="min-w-0 rounded-[18px] border border-white/10 bg-white/[0.035] p-4"><button type="button" onClick={() => setExpandedConversation((current) => current === conversation.id ? null : conversation.id)} className="flex w-full items-start justify-between gap-3 text-left"><div><p className="font-medium text-white">Revisão de conversa</p><p className="mt-1 text-xs text-slate-500">{new Date(conversation.createdAt).toLocaleDateString("pt-BR")}</p></div><Badge variant={conversation.scoreTotal >= 80 ? "default" : "outline"}>{conversation.scoreTotal}%</Badge></button>{expandedConversation === conversation.id ? <div className="mt-4 border-t border-white/10 pt-4"><p className="max-h-72 overflow-y-auto whitespace-pre-wrap pr-1 text-sm leading-6 text-slate-300">{conversation.conversationText}</p>{conversation.report ? <div className="mt-4 rounded-xl border border-white/10 bg-white/[0.04] p-3"><p className="text-sm font-medium text-white">Feedback da análise</p><p className="mt-1 text-sm leading-5 text-slate-300">{conversation.report.feedback_para_o_vendedor}</p><p className="mt-2 text-xs text-[#FFCF70]">Próxima ação: {conversation.report.proxima_acao}</p></div> : null}</div> : null}</div>) : <p className="text-sm text-slate-400">Nenhuma conversa revisada ainda.</p>}</div>
        </GlassCard>
      </section>

      <Dialog open={resetOpen} onOpenChange={setResetOpen}>
        <DialogContent className="max-w-lg border-white/10 bg-[#081020] text-white">
          <DialogHeader><DialogTitle>Resetar score de {seller.name}</DialogTitle><DialogDescription className="text-slate-400">O score irá para zero, o nível e o limite de leads serão zerados, e a aprovação para EVA será revogada. Histórico, aulas, provas e simulações continuarão preservados para auditoria.</DialogDescription></DialogHeader>
          <div className="grid gap-2"><Label htmlFor="reset-reason">Justificativa obrigatória</Label><Textarea id="reset-reason" value={resetReason} onChange={(event) => setResetReason(event.target.value)} placeholder="Descreva por que este score precisa ser resetado." className="min-h-24 rounded-2xl bg-white/[0.055]" /></div>
          <DialogFooter className="bg-white/[0.03]"><Button variant="outline" className="rounded-xl" onClick={() => setResetOpen(false)}>Cancelar</Button><Button variant="destructive" className="rounded-xl" disabled={resetting || resetReason.trim().length < 8} onClick={() => void resetScore()}>{resetting ? "Resetando..." : "Confirmar reset"}</Button></DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

export function AdminLeadsView() {
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Admin leads" title="Fila e distribuição de leads" description="Visualize bloqueios, prioridade, limite diário e atribuição por prontidão." />
      <LeadsView />
    </div>
  );
}

export function AdminSimulationsView() {
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Admin simulações" title="Monitoramento de roleplays" description="Acompanhe aprovações, objeções difíceis e reincidência de riscos." />
      <SimulationsView />
    </div>
  );
}

export function AdminComplianceView() {
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Compliance" title="Eventos e reforco de aprendizado" description="Frases de risco, severidade, reincidência e bloqueios de leads." />
      <GlassCard>
        <div className="grid gap-3">
          {["Atestado garantido", "Substitui PCMSO", "Consulta sempre imediata"].map((phrase, index) => (
            <div key={phrase} className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-4">
              <div className="flex items-center gap-3">
                {index < 2 ? <ShieldAlert className="size-4 text-[#FCA5A5]" /> : <AlertTriangle className="size-4 text-[#F59E0B]" />}
                <span className="text-sm text-slate-200">{phrase}</span>
              </div>
              <Badge variant={index < 2 ? "destructive" : "outline"}>{index < 2 ? "Crítico" : "Atenção"}</Badge>
            </div>
          ))}
        </div>
      </GlassCard>
    </div>
  );
}

export function AdminContentView() {
  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Conteúdo" title="Catálogo de módulos" description="Base de aulas, quizzes, flashcards, prompts e exercícios práticos." />
      <TrainingView />
    </div>
  );
}

export function AdminReportsView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);

  return (
    <div className="grid gap-6">
      <PageHeader eyebrow="Relatórios" title="Performance comercial e segurança" description="Score médio, liberação de leads, infrações e conversões." />
      <GlassCard>
        <PerformanceChart data={data.scoreHistory} />
      </GlassCard>
      <section className="grid gap-4 md:grid-cols-3">
        <AIInsightCard title="Risco principal" body="Preco cedo demais aparece em 38% das simulacoes reprovadas." />
        <AIInsightCard title="Melhor alavanca" body="Vendedores com 3+ perguntas SPIN convertem 22% melhor." />
        <AIInsightCard title="Acao recomendada" body="Reforco curto de compliance para vendedores com eventos criticos." />
      </section>
    </div>
  );
}

export function RootAdminView() {
  const seller = useSessionSeller();
  const { data } = useAcademyData(seller);
  const [search, setSearch] = useState("");
  const [filter, setFilter] = useState<"all" | "risk" | "certified" | "blocked" | "approved" | "eva-pending" | "level3plus">("all");
  const [actionStatus, setActionStatus] = useState("");
  const atRisk = data.sellers.filter((item) => item.complianceStatus !== "safe" || item.scoreTotal < 70);
  const topSellers = [...data.sellers].sort((a, b) => b.scoreTotal - a.scoreTotal).slice(0, 5);
  const filteredSellers = useMemo(() => {
    const term = search.trim().toLowerCase();
    return data.sellers.filter((student) => {
      const matchesTerm = !term || [student.name, student.email, student.centralUserId ?? ""].some((value) => value.toLowerCase().includes(term));
      const matchesFilter =
        filter === "all" ||
        (filter === "risk" && (student.complianceStatus !== "safe" || student.scoreTotal < 70)) ||
        (filter === "certified" && Boolean(student.certifiedAt)) ||
        (filter === "blocked" && Boolean(student.blockedUntil)) ||
        (filter === "approved" && Boolean(student.approved)) ||
        (filter === "eva-pending" && !student.approved && student.scoreTotal >= 70 && student.complianceStatus === "safe") ||
        (filter === "level3plus" && student.currentLevel >= 3);
      return matchesTerm && matchesFilter;
    });
  }, [data.sellers, filter, search]);

  async function runRootAction(action: string, targetSellerId: string, payload: Record<string, unknown> = {}) {
    setActionStatus("Executando acao...");
    const response = await fetch(`/api/admin/root/students/${targetSellerId}/${action}`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload),
    });
    setActionStatus(response.ok ? "Acao registrada com auditoria. Recarregue para ver os dados atualizados." : "Nao foi possivel executar a acao.");
  }

  const exportHref = `/api/admin/root/export?filter=${encodeURIComponent(filter)}&q=${encodeURIComponent(search.trim())}`;

  return (
    <div className="grid gap-6">
      <PageHeader
        eyebrow="Root Admin"
        title="Academy Command Center"
        description="Autoridade total para ver alunos, desempenho, compliance, leads, CRM, certificacao e auditoria operacional."
        action={<Button asChild className="rounded-2xl"><a href={exportHref}>Exportar CSV</a></Button>}
      />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard label="Alunos totais" value={data.sellers.length} helper="Todos os perfis Academy" icon={<Users className="size-5" />} tone="blue" />
        <MetricCard label="Score medio" value={data.adminOverview.averageScore} helper="Calculado do Postgres" icon={<BarChart3 className="size-5" />} tone="amber" />
        <MetricCard label="Em risco" value={atRisk.length} helper="Score baixo ou compliance" icon={<ShieldAlert className="size-5" />} tone="red" />
        <MetricCard label="Certificados" value={data.adminOverview.certifiedSellers} helper="Especialistas MobiMedical" icon={<Award className="size-5" />} tone="green" />
      </section>
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard label="Aprovados EVA" value={data.adminOverview.approvedSellers} helper="Elegiveis para integracao" icon={<CheckCircle2 className="size-5" />} tone="green" />
        <MetricCard label="Bloqueados" value={data.adminOverview.blockedSellers} helper="Bloqueio ativo" icon={<Lock className="size-5" />} tone="red" />
        <MetricCard label="Conversao media" value={`${data.adminOverview.averageConversionRate}%`} helper="Por vendedor" icon={<Target className="size-5" />} tone="blue" />
        <MetricCard label="Resposta media" value={`${data.adminOverview.averageResponseRate}%`} helper="SLA comercial" icon={<Activity className="size-5" />} tone="amber" />
      </section>
      <section className="grid gap-6 xl:grid-cols-[1.2fr_0.8fr]">
        <GlassCard>
          <div className="flex flex-col gap-4 lg:flex-row lg:items-center lg:justify-between">
            <div>
              <h2 className="text-xl font-semibold text-white">Todos os alunos</h2>
              <p className="mt-1 text-sm text-slate-400">Filtre por nome, e-mail, risco, bloqueio, nivel, EVA ou certificacao.</p>
            </div>
            <Badge variant="outline">{filteredSellers.length} de {data.sellers.length}</Badge>
          </div>
          <div className="mt-5 grid gap-3 md:grid-cols-[1fr_auto]">
            <Input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Buscar aluno ou e-mail" className="rounded-2xl bg-white/[0.055]" />
            <select value={filter} onChange={(event) => setFilter(event.target.value as typeof filter)} className="h-10 rounded-2xl border border-white/10 bg-[#111A28] px-3 text-sm text-white">
              <option value="all">Todos</option>
              <option value="risk">Em risco</option>
              <option value="blocked">Bloqueados</option>
              <option value="certified">Certificados</option>
              <option value="approved">Aprovados</option>
              <option value="eva-pending">Pendentes EVA</option>
              <option value="level3plus">Nivel 3+</option>
            </select>
          </div>
          {actionStatus ? <div className="mt-4 rounded-2xl border border-[#FFB620]/25 bg-[#FFB620]/10 p-3 text-sm text-[#FFCF70]">{actionStatus}</div> : null}
          <div className="mt-5 grid gap-3">
            {filteredSellers.length === 0 ? (
              <div className="rounded-[20px] border border-dashed border-white/10 bg-white/[0.025] p-5 text-sm text-slate-400">
                Nenhum aluno encontrado para o filtro atual.
              </div>
            ) : filteredSellers.map((student) => (
              <div key={student.id} className="grid gap-3 rounded-[18px] border border-white/10 bg-white/[0.035] p-4 xl:grid-cols-[1fr_auto_auto_auto] xl:items-center">
                <Link href={`/app/admin/sellers/${student.id}`} className="min-w-0">
                  <p className="truncate font-medium text-white">{student.name}</p>
                  <p className="truncate text-sm text-slate-400">{student.email} - Nivel {student.currentLevel} - CRM {student.crmCompletionRate}%</p>
                </Link>
                <ComplianceBadge status={student.complianceStatus} />
                <Badge variant={student.approved ? "default" : "outline"}>{student.approved ? "Aprovado" : "Nao aprovado"}</Badge>
                <Badge variant={student.blockedUntil ? "destructive" : "outline"}>Score {student.scoreTotal}</Badge>
                <div className="flex flex-wrap gap-2">
                  <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("recalculate-score", student.id, { reason: "Recalculo manual pelo root admin" })}>Recalcular</Button>
                  <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("adjust-lead-limit", student.id, { limit: 0, reason: "Pausa manual de leads" })}>Pausar leads</Button>
                  <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("require-retraining", student.id, { reason: "Reforco de aprendizado exigido pelo root admin" })}>Reforcar</Button>
                  {student.approved ? (
                    <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("revoke-approval", student.id, { reason: "Revogacao de aprovacao para recebimento de leads do EVA" })}>Revogar</Button>
                  ) : (
                    <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("approve", student.id, { reason: "Aprovacao para recebimento de leads do EVA" })}>Aprovar</Button>
                  )}
                  {student.blockedUntil ? (
                    <Button size="sm" variant="outline" className="rounded-xl" onClick={() => runRootAction("unblock", student.id, { reason: "Desbloqueio manual pelo root admin" })}>Desbloquear</Button>
                  ) : (
                    <Button size="sm" variant="destructive" className="rounded-xl" onClick={() => runRootAction("block", student.id, { reason: "Bloqueio manual pelo root admin" })}>Bloquear</Button>
                  )}
                </div>
              </div>
            ))}
          </div>
        </GlassCard>
        <div className="grid content-start gap-4">
          <GlassCard>
            <h2 className="text-xl font-semibold text-white">Top performance</h2>
            <div className="mt-4 grid gap-3">
              {topSellers.length ? topSellers.map((student) => (
                <div key={student.id} className="flex items-center justify-between rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                  <span className="truncate text-sm text-slate-300">{student.name}</span>
                  <Badge variant="outline">{student.scoreTotal}</Badge>
                </div>
              )) : <p className="text-sm text-slate-400">Sem alunos sincronizados.</p>}
            </div>
          </GlassCard>
          <GlassCard>
            <h2 className="text-xl font-semibold text-white">Auditoria recente</h2>
            <div className="mt-4 grid gap-3">
              {data.adminAuditLogs.length ? data.adminAuditLogs.slice(0, 6).map((log) => (
                <div key={log.id} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-3">
                  <div className="flex items-center justify-between gap-3">
                    <span className="text-sm font-medium text-white">{log.action}</span>
                    <span className="text-xs text-slate-500">{new Date(log.createdAt).toLocaleDateString("pt-BR")}</span>
                  </div>
                  <p className="mt-1 text-xs leading-5 text-slate-400">{log.targetSellerName ?? "Aluno"}: {log.reason}</p>
                </div>
              )) : <p className="text-sm text-slate-400">Nenhuma acao critica registrada ainda.</p>}
            </div>
          </GlassCard>
        </div>
      </section>
    </div>
  );
}

export function ForgotPasswordView() {
  return (
    <main className="flex min-h-screen items-center justify-center px-4 py-8">
      <GlassCard className="w-full max-w-md p-6">
        <Badge variant="outline">Recuperação</Badge>
        <h1 className="mt-5 text-2xl font-semibold text-white">Redefinir senha</h1>
        <p className="mt-2 text-sm leading-6 text-slate-400">
          As senhas da Academy são gerenciadas pelo Gestor Central YATTA. Solicite uma nova senha para um admin ou master da Yatta Tecnologia.
        </p>
        <div className="mt-6 grid gap-4">
          <div className="rounded-2xl border border-[#FFB620]/25 bg-[#FFB620]/10 p-4 text-sm leading-6 text-[#FFCF70]">
            O Academy nunca armazena sua senha. A redefinição acontece no cadastro central de usuários.
          </div>
          <Button asChild variant="link"><Link href="/login">Voltar para login</Link></Button>
        </div>
      </GlassCard>
    </main>
  );
}



import { useEffect, useState, useRef } from "react";
import { useParams } from "react-router-dom";
import { clinicBookingMessage } from "../../supabase/functions/_shared/clinic-booking-message";
import {
  formatSpecialtiesForAgent,
  normalizeSpecialties,
} from "../../supabase/functions/_shared/clinic-catalog";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import {
  Send,
  RotateCcw,
  FileText,
  Share2,
  CheckCircle2,
  Loader2,
  Pencil,
  Stethoscope,
  Copy,
  Trash2,
  CheckCircle,
  XCircle,
  MinusCircle,
} from "lucide-react";
import { toast } from "sonner";
import { compileAgentPrompt } from "@/lib/compilePrompt";
import {
  parseLeadFields,
  stripClinicTokens,
  checkChecklist,
  buildRepromptForMissing,
  buildCreatePayload,
  validateField,
  type LeadData,
} from "@/lib/clinicSimulator";
import { runHybridCapture } from "../../supabase/functions/_shared/leadExtractor";
import { describeError } from "@/lib/eva/conversation-errors";

type Msg = { role: "user" | "assistant" | "system"; content: string };
type ClinicMode = "off" | "dryrun";
type LogEntry = {
  ts: string;
  type: "capture" | "state" | "checklist" | "reprompt" | "api_call" | "api_response" | "info";
  data: unknown;
};

const SIM_PHONE = "5511999999999";
const MAX_RELOOPS = 4;
const simulatorAgentColumns =
  "id, type, llm_provider, llm_model, prompt_compiled, custom_prompt_enabled";
const simulatorClinicColumns =
  "agent_id, enabled, required_fields, free_consult_label, registration_link, portal_url, scheduling_enabled, pronto_atendimento_enabled, magic_link_enabled, payment_flow, sla_minutes, pricing_rules, path1_specialty_ids, path2_specialty_ids, free_trial_enabled, free_trial_tag_name, free_trial_days, free_trial_set_expiry, keep_open_after_account";

function stripSchedulingMarkers(text: string): string {
  return String(text || "")
    .replace(/^[ \t]*GET_SPECIALTIES[ \t]*$/gim, "")
    .replace(/^[ \t]*GET_DAYS:[^\n]*$/gim, "")
    .replace(/^[ \t]*GET_TIMES:[^\n]*$/gim, "")
    .replace(/^[ \t]*CREATE_CONSULTATION:[^\n]*$/gim, "")
    .replace(/^[ \t]*SEND_MAGIC_LINK[ \t]*$/gim, "")
    .replace(/^[ \t]*CREATE_TEST_ACCOUNT[ \t]*$/gim, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

export default function SimulatorPage() {
  const { id } = useParams();
  const [agent, setAgent] = useState<any>(null);
  const [config, setConfig] = useState<any>(null);
  const [clinicCfg, setClinicCfg] = useState<any>(null);
  const [messages, setMessages] = useState<Msg[]>([]);
  const [input, setInput] = useState("");
  const [loading, setLoading] = useState(false);
  const [typing, setTyping] = useState(false);
  const [transferred, setTransferred] = useState(false);
  const [shareToken, setShareToken] = useState<string | null>(null);
  const [showPrompt, setShowPrompt] = useState(false);
  const [editPromptOpen, setEditPromptOpen] = useState(false);
  const [editedPrompt, setEditedPrompt] = useState("");
  const [savingPrompt, setSavingPrompt] = useState(false);
  const [clinicMode, setClinicMode] = useState<ClinicMode>("dryrun");
  const [leadData, setLeadData] = useState<LeadData>({});
  const [accountCreated, setAccountCreated] = useState(false);
  const [logs, setLogs] = useState<LogEntry[]>([]);
  const messagesEndRef = useRef<HTMLDivElement>(null);

  const clinicEnabled = !!clinicCfg?.enabled;
  const requiredFields: string[] =
    Array.isArray(clinicCfg?.required_fields) && clinicCfg.required_fields.length > 0
      ? clinicCfg.required_fields
      : ["name", "cpf"];

  const pushLog = (type: LogEntry["type"], data: unknown) =>
    setLogs((prev) => [...prev, { ts: new Date().toLocaleTimeString(), type, data }]);

  useEffect(() => {
    if (!id) return;
    const fetch = async () => {
      const { data: ag } = await supabase
        .from("agents")
        .select(simulatorAgentColumns)
        .eq("id", id)
        .single();
      const { data: cfg } = await supabase
        .from("agent_config")
        .select("*")
        .eq("agent_id", id)
        .maybeSingle();
      const { data: cc } = await supabase
        .from("agent_clinic_config")
        .select(simulatorClinicColumns)
        .eq("agent_id", id)
        .maybeSingle();
      setAgent(ag);
      setConfig(cfg);
      setClinicCfg(cc);

      if (ag && cfg) {
        const welcomeMsg =
          ag.type === "receptive"
            ? cfg.welcome_message || "Olá! Como posso ajudar?"
            : cfg.first_prospecting_message || "Olá! Tudo bem?";
        const formatted = welcomeMsg
          .replace("{{nome_contato}}", "Visitante")
          .replace("{{nome_agente}}", cfg.agent_persona_name || "Agente")
          .replace("{{empresa}}", cfg.company_name || "Empresa");
        setMessages([{ role: "assistant", content: formatted }]);
      }
    };
    fetch();
  }, [id]);

  useEffect(() => {
    messagesEndRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [messages]);

  // Process a raw AI response: extract clinic tokens, log, update state, maybe call API.
  const processClinicTokens = async (
    rawText: string,
    convForCapture: Msg[],
  ): Promise<{ visible: string; systemReprompt?: string; credentialsMsg?: string }> => {
    if (!clinicEnabled || clinicMode === "off") {
      return { visible: stripSchedulingMarkers(stripClinicTokens(rawText)) };
    }

    // 1) Captures via SET_LEAD_FIELD markers emitted by the LLM
    const captures = parseLeadFields(rawText);
    const nextData: LeadData = { ...leadData };
    for (const c of captures) {
      pushLog("capture", { source: "llm-marker", ...c });
      if (c.ok) nextData[c.field] = c.normalized;
    }

    // 2) Deterministic regex capture over the last user turn
    const hybrid = runHybridCapture(convForCapture, requiredFields, nextData);
    for (const [f, v] of Object.entries(hybrid.captured)) {
      if (!v) continue;
      const check = validateField(f, v);
      pushLog("capture", { source: "auto-regex", field: f, raw: v, ok: check.ok });
      if (check.ok) nextData[f] = check.normalized;
    }

    // 3) LLM fallback (same provider/model/api_key as the agent) if a required field
    //    is still missing AFTER the assistant asked for it at least once.
    if (hybrid.needsLLMFallback) {
      try {
        const { data: extra } = await supabase.functions.invoke("extract-lead-data", {
          body: {
            history: convForCapture,
            required_fields: requiredFields,
            current_data: nextData,
            agent_id: id,
          },
        });
        const cap = ((extra as any)?.captured || {}) as Record<string, string>;
        for (const [f, v] of Object.entries(cap)) {
          if (!v || nextData[f]) continue;
          const check = validateField(f, v);
          pushLog("capture", { source: "llm-extractor", field: f, raw: v, ok: check.ok });
          if (check.ok) nextData[f] = check.normalized;
        }
      } catch (e: any) {
        pushLog("info", `LLM extractor falhou: ${e?.message || e}`);
      }
    }

    if (JSON.stringify(nextData) !== JSON.stringify(leadData)) {
      setLeadData(nextData);
      pushLog("state", { ...nextData });
    }

    const wantsCreate = /CREATE_CLINIC_ACCOUNT/.test(rawText);
    let systemReprompt: string | undefined;
    let credentialsMsg: string | undefined;

    const buildActivationMessage = () => {
      const activationUrl = String((clinicCfg as any)?.registration_link || "").trim();
      return (
        `Prontinho! Seu cadastro na clínica foi criado com sucesso ✅\n\n` +
        (activationUrl
          ? `🔗 Crie seu acesso com segurança: ${activationUrl}\n\n`
          : "Um atendente vai concluir a ativação do seu acesso por aqui.\n\n") +
        `Por segurança, não enviamos senhas previsíveis nem usamos CPF como senha.`
      );
    };

    if (wantsCreate) {
      if (accountCreated) {
        pushLog("info", "CREATE_CLINIC_ACCOUNT ignorado: conta já criada nesta sessão.");
      } else {
        const check = checkChecklist(nextData, requiredFields);
        pushLog("checklist", { required: requiredFields, ...check });
        if (check.missing.length > 0 || check.invalid.length > 0) {
          systemReprompt = buildRepromptForMissing(check.missing, check.invalid);
          pushLog("reprompt", systemReprompt);
        } else {
          const payload = buildCreatePayload(nextData, requiredFields, SIM_PHONE);
          pushLog("api_call", {
            mode: "dryrun",
            body: payload,
          });
          pushLog("api_response", {
            mode: "dryrun",
            status: 200,
            response: {
              ok: true,
              id: `mock_${Date.now()}`,
              note: "dry-run: nenhuma chamada real feita",
            },
          });
          setAccountCreated(true);
          credentialsMsg = buildActivationMessage();
          pushLog("info", "Orientação segura de ativação enviada (dry-run)");
        }
      }
    }

    // Free-trial account marker — handled before scheduling markers because it
    // terminates in credentials (just like CREATE_CLINIC_ACCOUNT).
    const wantsTestAccount = /^[ \t]*CREATE_TEST_ACCOUNT[ \t]*$/im.test(rawText);
    if (wantsTestAccount) {
      if (accountCreated) {
        pushLog("info", "CREATE_TEST_ACCOUNT ignorado: conta já criada nesta sessão.");
      } else if (!nextData.cpf || !nextData.name) {
        systemReprompt = `[SYSTEM: para criar o teste grátis faltam dados. Peça ${!nextData.name ? "o nome completo" : ""}${!nextData.name && !nextData.cpf ? " e " : ""}${!nextData.cpf ? "o CPF" : ""} antes de criar a conta de teste.]`;
        pushLog("reprompt", systemReprompt);
      } else {
        pushLog("api_call", {
          action: "create_test_account",
          mode: "dryrun",
          params: { cpf: nextData.cpf, name: nextData.name },
        });
        const { data, error } = await supabase.functions.invoke("simulator-mobmedical", {
          body: {
            agent_id: id,
            action: "create_test_account",
            params: { cpf: nextData.cpf, name: nextData.name, phone: SIM_PHONE },
            mode: "dryrun",
          },
        });
        pushLog("api_response", error ? { error: error.message } : data);
        if (!error && (data as any)?.ok) {
          const r = (data as any).result || {};
          const days = (clinicCfg as any)?.free_trial_days ?? 7;
          setAccountCreated(true);
          const baseCred = buildActivationMessage();
          credentialsMsg = baseCred.replace(
            "foi criado com sucesso",
            `de teste (${days} dias) foi criado com sucesso`,
          );
          pushLog(
            "info",
            `Conta de teste criada (tag: ${r?.tag?.name ?? "—"}, expira: ${r?.plan_expiry_date ?? "n/d"})`,
          );
        } else {
          const errMsg = error?.message || (data as any)?.error || "erro desconhecido";
          systemReprompt = `[SYSTEM: não foi possível criar a conta de teste (${errMsg}). Peça desculpas e ofereça tentar novamente ou falar com um atendente.]`;
          pushLog("reprompt", systemReprompt);
        }
      }
    }

    // Scheduling / pronto-atendimento markers — only if neither the regular clinic
    // account nor the free-trial account flow produced a systemReprompt or credentialsMsg.
    if (!wantsTestAccount && !credentialsMsg && !systemReprompt) {
      const createM = rawText.match(
        /^[ \t]*CREATE_CONSULTATION:specialty=([^&\s]+)&date=([0-9-]+)&time=([0-9:]+)[ \t]*$/im,
      );
      const hasMagic = /^[ \t]*SEND_MAGIC_LINK[ \t]*$/im.test(rawText);
      const timesM = rawText.match(/^[ \t]*GET_TIMES:specialty=([^&\s]+)&date=([0-9-]+)[ \t]*$/im);
      const daysM = rawText.match(/^[ \t]*GET_DAYS:specialty=([^\s&]+)[ \t]*$/im);
      const hasGetSpec = /^[ \t]*GET_SPECIALTIES[ \t]*$/im.test(rawText);

      const backendMode = "dryrun" as const;
      const invoke = async (action: string, params: Record<string, unknown>) => {
        pushLog("api_call", { action, mode: backendMode, params });
        const { data, error } = await supabase.functions.invoke("simulator-mobmedical", {
          body: { agent_id: id, action, params, mode: backendMode },
        });
        pushLog("api_response", error ? { error: error.message } : data);
        return { data: data as any, error };
      };

      if (createM) {
        const specId = createM[1];
        const date = createM[2];
        const time = createM[3];
        if (!nextData.cpf) {
          systemReprompt = `[SYSTEM: falta o CPF do paciente antes de agendar — peça o CPF.]`;
          pushLog("reprompt", systemReprompt);
        } else {
          const { data, error } = await invoke("create_consultation", {
            patient_cpf: nextData.cpf,
            specialty_id: specId,
            date,
            time,
            name: nextData.name,
            phone: SIM_PHONE,
          });
          if (!error && data?.ok) {
            systemReprompt = clinicBookingMessage();
          } else {
            const errMsg = error?.message || data?.error || "erro desconhecido";
            systemReprompt = `[SYSTEM: não foi possível agendar (${errMsg}). Peça desculpas e ofereça tentar outro horário.]`;
          }
          pushLog("reprompt", systemReprompt);
        }
      } else if (hasMagic) {
        if (!nextData.cpf) {
          systemReprompt = `[SYSTEM: falta o CPF para gerar o acesso — peça o CPF.]`;
          pushLog("reprompt", systemReprompt);
        } else {
          const { data, error } = await invoke("magic_link", {
            cpf: nextData.cpf,
            name: nextData.name,
            phone: SIM_PHONE,
          });
          if (!error && data?.ok) {
            const link = data.result?.magic_link ?? "(sem link)";
            const sla = (clinicCfg as any)?.sla_minutes ?? 4;
            systemReprompt = `[SYSTEM: magic link gerado: ${link}. Envie ao lead reforçando que ele será atendido em até ${sla} minutos.]`;
          } else {
            const errMsg = error?.message || data?.error || "erro desconhecido";
            systemReprompt = `[SYSTEM: não foi possível gerar o acesso agora (${errMsg}). Peça o CPF novamente ou ofereça tentar em instantes.]`;
          }
          pushLog("reprompt", systemReprompt);
        }
      } else if (timesM) {
        const specId = timesM[1];
        const date = timesM[2];
        const { data, error } = await invoke("list_times", {
          specialty: specId,
          date,
          patient_cpf: nextData.cpf || undefined,
        });
        const list =
          !error && data?.ok
            ? JSON.stringify(data.result)
            : `(erro: ${error?.message || data?.error || "?"})`;
        systemReprompt = `[SYSTEM: horários disponíveis em ${date}: ${list}. Apresente ao lead e após a escolha emita CREATE_CONSULTATION:specialty=${specId}&date=${date}&time=<HH:MM> em linha própria.]`;
        pushLog("reprompt", systemReprompt);
      } else if (daysM) {
        const specId = daysM[1];
        const { data, error } = await invoke("list_days", {
          specialty: specId,
          patient_cpf: nextData.cpf || undefined,
        });
        const list =
          !error && data?.ok
            ? JSON.stringify(data.result)
            : `(erro: ${error?.message || data?.error || "?"})`;
        systemReprompt = `[SYSTEM: dias disponíveis para a especialidade ${specId}: ${list}. Apresente ao lead e após a escolha emita GET_TIMES:specialty=${specId}&date=<YYYY-MM-DD> em linha própria.]`;
        pushLog("reprompt", systemReprompt);
      } else if (hasGetSpec) {
        const { data, error } = await invoke("list_specialties", {});
        if (!error && data?.ok && Array.isArray(data.result)) {
          // Fonte única: mesma normalização e regra de preço do portal e do agente.
          const lines = formatSpecialtiesForAgent(normalizeSpecialties(data.result));
          systemReprompt = `[SYSTEM: especialidades disponíveis:\n${lines}\nApresente ao lead de forma natural (sem expor ids). Após a escolha, emita GET_DAYS:specialty=<id> em linha própria.]`;
        } else {
          const errMsg = error?.message || data?.error || "erro desconhecido";
          systemReprompt = `[SYSTEM: não foi possível listar especialidades agora (${errMsg}). Peça desculpas e ofereça tentar novamente.]`;
        }
        pushLog("reprompt", systemReprompt);
      }
    }

    return {
      visible: stripSchedulingMarkers(stripClinicTokens(rawText)),
      systemReprompt,
      credentialsMsg,
    };
  };

  const sendMessage = async (overrideText?: string) => {
    const text = (overrideText ?? input).trim();
    if (!text || loading || !agent) return;
    if (!overrideText) setInput("");

    const userMsg: Msg = { role: "user", content: text };
    setMessages((prev) => [...prev, userMsg]);
    setTyping(true);
    await new Promise((r) => setTimeout(r, 600 + Math.random() * 900));
    setTyping(false);
    setLoading(true);

    try {
      const { data, error } = await supabase.functions.invoke("simulate-chat", {
        body: {
          messages: [...messages, userMsg],
          agent_id: id,
          simulation_mode: "off",
        },
      });

      if (error || (data as any)?.error) {
        toast.error((data as any)?.error || error?.message || "Erro");
        setLoading(false);
        return;
      }
      const aiResponse: string = data?.response || "";
      if (!aiResponse) {
        toast.error("Resposta vazia");
        setLoading(false);
        return;
      }

      const { visible, systemReprompt, credentialsMsg } = await processClinicTokens(aiResponse, [
        ...messages,
        userMsg,
        { role: "assistant", content: aiResponse },
      ]);

      const WAIT_PHRASE_RE =
        /(um\s+momento|s[óo]\s+um\s+instante|aguarde|vou\s+(verificar|consultar|checar)|verificando|checando|deixa\s+eu\s+(verificar|consultar))/i;
      const waitReprompt =
        "[SYSTEM: você disse ao lead que iria verificar/aguardar, mas não emitiu o marcador. Emita AGORA, em linha própria e nesta mesma resposta, o marcador correspondente ao próximo passo do agendamento (GET_SPECIALTIES / GET_DAYS:specialty=<id> / GET_TIMES:specialty=<id>&date=<YYYY-MM-DD> / CREATE_CONSULTATION:specialty=<id>&date=<YYYY-MM-DD>&time=<HH:MM> / SEND_MAGIC_LINK). Não escreva texto de espera sem o marcador.]";
      const initialIsWaitOnly =
        !systemReprompt && !credentialsMsg && WAIT_PHRASE_RE.test(visible || "");

      if (!initialIsWaitOnly) {
        setMessages((prev) => [
          ...prev,
          { role: "assistant", content: visible || "(mensagem oculta: só continha marcadores)" },
        ]);
      }

      if (credentialsMsg) {
        await new Promise((r) => setTimeout(r, 400));
        setMessages((prev) => [...prev, { role: "assistant", content: credentialsMsg }]);
        setTransferred(true);
        setLoading(false);
        return;
      }

      if (config?.qualification_questions) {
        const qCount = (config.qualification_questions as any[]).length;
        const userMsgCount = [...messages, userMsg].filter((m) => m.role === "user").length;
        if (qCount > 0 && userMsgCount >= qCount) setTransferred(true);
      }

      // Reloop: while the last processed response yields a systemReprompt, inject it
      // and re-invoke simulate-chat. Bounded by MAX_RELOOPS to avoid runaway loops.
      let currentReprompt = systemReprompt ?? (initialIsWaitOnly ? waitReprompt : undefined);
      let lastVisible = visible;
      const conv: Msg[] = [...messages, userMsg, { role: "assistant", content: visible }];
      let iter = 0;
      while (currentReprompt && iter < MAX_RELOOPS) {
        iter += 1;
        const sysMsg: Msg = { role: "system", content: currentReprompt };
        setMessages((prev) => [...prev, sysMsg]);
        conv.push(sysMsg);
        setTyping(true);
        await new Promise((r) => setTimeout(r, 500));
        const followup = await supabase.functions.invoke("simulate-chat", {
          body: {
            messages: conv,
            agent_id: id,
            simulation_mode: "off",
          },
        });
        setTyping(false);
        const followupText: string = (followup.data as any)?.response || "";
        if (!followupText) break;
        const processed = await processClinicTokens(followupText, [
          ...conv,
          { role: "assistant", content: followupText },
        ]);
        const isWaitOnly =
          !processed.systemReprompt &&
          !processed.credentialsMsg &&
          WAIT_PHRASE_RE.test(processed.visible || "");
        if (!isWaitOnly) {
          setMessages((prev) => [
            ...prev,
            { role: "assistant", content: processed.visible || "(sem texto)" },
          ]);
        }
        conv.push({ role: "assistant", content: processed.visible });
        lastVisible = processed.visible;
        if (processed.credentialsMsg) {
          await new Promise((r) => setTimeout(r, 400));
          setMessages((prev) => [
            ...prev,
            { role: "assistant", content: processed.credentialsMsg! },
          ]);
          setTransferred(true);
          setLoading(false);
          return;
        }
        currentReprompt = processed.systemReprompt ?? (isWaitOnly ? waitReprompt : undefined);
      }
      void lastVisible;
    } catch (e: any) {
      toast.error(describeError(e, "Erro ao processar mensagem"));
    }
    setLoading(false);
  };

  const resetChat = () => {
    setMessages([]);
    setTransferred(false);
    setLeadData({});
    setAccountCreated(false);
    setLogs([]);
    if (config) {
      const welcomeMsg =
        agent?.type === "receptive"
          ? config.welcome_message || "Olá!"
          : config.first_prospecting_message || "Olá!";
      const formatted = welcomeMsg
        .replace("{{nome_contato}}", "Visitante")
        .replace("{{nome_agente}}", config.agent_persona_name || "Agente")
        .replace("{{empresa}}", config.company_name || "Empresa");
      setMessages([{ role: "assistant", content: formatted }]);
    }
  };

  const generateShareLink = async () => {
    if (!id) return;
    const { data, error } = await supabase
      .from("simulator_shares")
      .insert({ agent_id: id })
      .select()
      .single();
    if (error) {
      toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
      return;
    }
    setShareToken(data.token);
    const url = `${window.location.origin}/simulator/share/${data.token}`;
    await navigator.clipboard.writeText(url);
    toast.success("Link copiado");
  };

  const savePrompt = async () => {
    if (!id) return;
    setSavingPrompt(true);
    const { error } = await supabase
      .from("agents")
      .update({ prompt_compiled: editedPrompt, custom_prompt_enabled: true })
      .eq("id", id);
    setSavingPrompt(false);
    if (error) {
      toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
      return;
    }
    setAgent({ ...agent, prompt_compiled: editedPrompt, custom_prompt_enabled: true });
    toast.success("Prompt salvo.");
    setEditPromptOpen(false);
  };

  if (!agent) {
    return (
      <div className="flex justify-center py-12">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }

  const compiledPrompt =
    agent.prompt_compiled || (config ? compileAgentPrompt({ ...config, ...agent }) : "");
  const checklistState = checkChecklist(leadData, requiredFields);

  const fieldStatus = (f: string) => {
    if (checklistState.ok.includes(f))
      return { icon: <CheckCircle className="h-3 w-3 text-green-500" />, cls: "text-foreground" };
    if (checklistState.invalid.includes(f))
      return { icon: <XCircle className="h-3 w-3 text-destructive" />, cls: "text-destructive" };
    return {
      icon: <MinusCircle className="h-3 w-3 text-muted-foreground" />,
      cls: "text-muted-foreground",
    };
  };

  return (
    <div className="flex min-h-[calc(100dvh-6rem)] flex-col gap-0 overflow-hidden rounded-[1.5rem] border border-white/10 bg-white/[0.03] shadow-[0_20px_80px_rgba(0,0,0,0.24)] lg:-m-6 lg:h-[calc(100vh-5rem)] lg:flex-row lg:rounded-none lg:border-x-0">
      {/* Sidebar */}
      <div className="max-h-[42dvh] w-full space-y-4 overflow-y-auto border-b bg-background/80 p-4 backdrop-blur-xl lg:max-h-none lg:w-80 lg:shrink-0 lg:border-b-0 lg:border-r">
        <div>
          <h2 className="font-bold text-lg">{agent.name}</h2>
          <Badge variant="outline">{agent.type === "receptive" ? "Receptivo" : "Prospecção"}</Badge>
        </div>

        <div className="space-y-2">
          <Button variant="outline" size="sm" className="w-full justify-start" onClick={resetChat}>
            <RotateCcw className="mr-2 h-4 w-4" />
            Reiniciar
          </Button>
          <Button
            variant="outline"
            size="sm"
            className="w-full justify-start"
            onClick={() => setShowPrompt(!showPrompt)}
          >
            <FileText className="mr-2 h-4 w-4" />
            {showPrompt ? "Ocultar prompt" : "Ver prompt"}
          </Button>
          <Button
            variant="outline"
            size="sm"
            className="w-full justify-start"
            onClick={() => {
              setEditedPrompt(compiledPrompt);
              setEditPromptOpen(true);
            }}
          >
            <Pencil className="mr-2 h-4 w-4" />
            Editar prompt (avançado)
          </Button>
          <Button
            variant="outline"
            size="sm"
            className="w-full justify-start"
            onClick={generateShareLink}
          >
            <Share2 className="mr-2 h-4 w-4" />
            Compartilhar
          </Button>
        </div>

        {shareToken && (
          <Card>
            <CardContent className="p-3">
              <p className="text-xs text-muted-foreground break-all">
                {window.location.origin}/simulator/share/{shareToken}
              </p>
            </CardContent>
          </Card>
        )}

        {/* Clinic mode */}
        <Card>
          <CardHeader className="pb-2">
            <CardTitle className="text-xs flex items-center gap-1">
              <Stethoscope className="h-3 w-3" /> API Medical (clínica)
            </CardTitle>
          </CardHeader>
          <CardContent className="p-3 pt-0 space-y-1">
            {!clinicEnabled && (
              <p className="text-[11px] text-muted-foreground">
                Integração desativada neste agente. Ative no Step 6 do wizard para simular.
              </p>
            )}
            {clinicEnabled &&
              [
                { v: "off" as const, label: "Desligado", desc: "Ignora tokens da clínica" },
                { v: "dryrun" as const, label: "Dry-run", desc: "Simula tudo; NÃO chama API" },
              ].map((opt) => (
                <button
                  type="button"
                  key={opt.v}
                  onClick={() => setClinicMode(opt.v)}
                  className={`w-full text-left text-xs rounded px-2 py-1.5 border ${
                    clinicMode === opt.v
                      ? "border-primary bg-primary/10"
                      : "border-border hover:bg-muted"
                  }`}
                >
                  <div className="font-medium">{opt.label}</div>
                  <div className="text-muted-foreground text-[10px]">{opt.desc}</div>
                </button>
              ))}
          </CardContent>
        </Card>

        {/* Captured lead data */}
        {clinicEnabled && clinicMode !== "off" && (
          <Card>
            <CardHeader className="pb-2">
              <CardTitle className="text-xs">Dados capturados</CardTitle>
            </CardHeader>
            <CardContent className="p-3 pt-0 space-y-1">
              {requiredFields.map((f) => {
                const s = fieldStatus(f);
                return (
                  <div key={f} className={`flex items-center gap-2 text-[11px] ${s.cls}`}>
                    {s.icon}
                    <span className="font-mono">{f}</span>
                    <span className="ml-auto truncate max-w-[140px]">{leadData[f] || "—"}</span>
                  </div>
                );
              })}
              {accountCreated && (
                <div className="flex items-center gap-1 text-[11px] text-green-600 mt-1 pt-1 border-t">
                  <CheckCircle2 className="h-3 w-3" /> Conta criada nesta sessão
                </div>
              )}
            </CardContent>
          </Card>
        )}

        {/* Logs */}
        {clinicEnabled && clinicMode !== "off" && (
          <Card>
            <CardHeader className="pb-2 flex-row items-center justify-between space-y-0">
              <CardTitle className="text-xs">Log Medical ({logs.length})</CardTitle>
              <div className="flex gap-1">
                <Button
                  variant="ghost"
                  size="icon"
                  className="h-6 w-6"
                  onClick={() => {
                    navigator.clipboard.writeText(JSON.stringify(logs, null, 2));
                    toast.success("Log copiado");
                  }}
                  disabled={logs.length === 0}
                >
                  <Copy className="h-3 w-3" />
                </Button>
                <Button
                  variant="ghost"
                  size="icon"
                  className="h-6 w-6"
                  onClick={() => setLogs([])}
                  disabled={logs.length === 0}
                >
                  <Trash2 className="h-3 w-3" />
                </Button>
              </div>
            </CardHeader>
            <CardContent className="p-3 pt-0 space-y-2 max-h-80 overflow-y-auto">
              {logs.length === 0 && (
                <p className="text-[11px] text-muted-foreground">Sem eventos ainda.</p>
              )}
              {logs.map((l, i) => (
                <div key={i} className="text-[10px] border-l-2 border-primary/40 pl-2">
                  <div className="font-mono font-semibold flex justify-between">
                    <span>{l.type}</span>
                    <span className="text-muted-foreground">{l.ts}</span>
                  </div>
                  <pre className="whitespace-pre-wrap text-muted-foreground break-all">
                    {typeof l.data === "string" ? l.data : JSON.stringify(l.data, null, 2)}
                  </pre>
                </div>
              ))}
            </CardContent>
          </Card>
        )}

        {showPrompt && (
          <Card>
            <CardContent className="p-3">
              <pre className="text-xs whitespace-pre-wrap max-h-60 overflow-y-auto">
                {compiledPrompt}
              </pre>
            </CardContent>
          </Card>
        )}
      </div>

      {/* Chat */}
      <div className="flex min-h-[58dvh] min-w-0 flex-1 flex-col bg-muted/30 lg:min-h-0">
        {transferred && (
          <div className="bg-primary/20 text-primary px-4 py-3 text-sm font-medium flex items-center gap-2">
            <CheckCircle2 className="h-4 w-4" />
            Lead qualificado! Resumo seria enviado para {agent.transfer_number || "+55..."}
          </div>
        )}

        <div className="flex-1 overflow-y-auto p-4 space-y-3">
          {messages
            .filter((m) => m.role !== "system")
            .map((msg, i) => (
              <div
                key={i}
                className={`flex ${msg.role === "user" ? "justify-end" : "justify-start"}`}
              >
                <div
                  className={`max-w-[70%] rounded-xl px-4 py-2 text-sm ${
                    msg.role === "user"
                      ? "bg-primary/20 text-foreground rounded-br-sm"
                      : "bg-card text-foreground rounded-bl-sm border"
                  }`}
                >
                  <p className="whitespace-pre-wrap">{msg.content}</p>
                </div>
              </div>
            ))}
          {typing && (
            <div className="flex justify-start">
              <div className="bg-card border rounded-xl px-4 py-2 text-sm text-muted-foreground">
                digitando...
              </div>
            </div>
          )}
          <div ref={messagesEndRef} />
        </div>

        {accountCreated && (
          <div className="bg-emerald-500/15 text-emerald-700 dark:text-emerald-400 px-4 py-2 text-xs font-medium flex items-center gap-2 border-t">
            <CheckCircle2 className="h-3.5 w-3.5" />
            Conta criada — IA pausada. Atendimento humano assume daqui.
          </div>
        )}
        <div className="border-t p-3 bg-background">
          <div className="flex gap-2">
            <Input
              value={input}
              onChange={(e) => setInput(e.target.value)}
              onKeyDown={(e) => e.key === "Enter" && !e.shiftKey && sendMessage()}
              placeholder={
                accountCreated ? "IA pausada após criação da conta" : "Digite uma mensagem..."
              }
              disabled={loading || accountCreated}
            />
            <Button
              size="icon"
              onClick={() => sendMessage()}
              disabled={loading || accountCreated || !input.trim()}
            >
              {loading ? (
                <Loader2 className="h-4 w-4 animate-spin" />
              ) : (
                <Send className="h-4 w-4" />
              )}
            </Button>
          </div>
        </div>
      </div>

      <Dialog open={editPromptOpen} onOpenChange={setEditPromptOpen}>
        <DialogContent className="max-w-3xl">
          <DialogHeader>
            <DialogTitle>Editar prompt do agente</DialogTitle>
            <DialogDescription>
              Recurso avançado. Salvar marca o agente como "prompt customizado" — futuras edições
              nos campos do wizard não regeneram este texto.
            </DialogDescription>
          </DialogHeader>
          <Textarea
            value={editedPrompt}
            onChange={(e) => setEditedPrompt(e.target.value)}
            rows={20}
            className="font-mono text-xs"
          />
          <p className="text-xs text-muted-foreground">{editedPrompt.length} caracteres</p>
          <DialogFooter>
            <Button variant="outline" onClick={() => setEditPromptOpen(false)}>
              Cancelar
            </Button>
            <Button onClick={savePrompt} disabled={savingPrompt || !editedPrompt.trim()}>
              {savingPrompt ? "Salvando..." : "Salvar prompt"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

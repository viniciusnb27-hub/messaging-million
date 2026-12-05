import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { describeError } from "@/lib/eva/conversation-errors";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_automation_rpc_failed");

export type EvaAgentVersion = {
  id: string;
  agent_key: string;
  version: number;
  name: string;
  lifecycle_status: string;
  model_key?: string | null;
  prompt_hash: string;
  prompt_source_ref?: string | null;
  customer_facing: boolean;
  customer_effect_allowed: boolean;
  immutable: boolean;
  created_at: string;
};

export type EvaWorkflow = {
  id: string;
  workflow_key: string;
  name: string;
  description?: string | null;
  status: string;
  current_version_id?: string | null;
};

export type EvaWorkflowVersion = {
  id: string;
  workflow_id: string;
  version: number;
  lifecycle_status: string;
  definition: Record<string, unknown>;
  content_hash: string;
  max_hops: number;
  max_retries: number;
  timeout_ms: number;
  immutable: boolean;
  created_at: string;
};

export type EvaWorkflowRun = {
  id: string;
  workflow_version_id: string;
  mode: "SHADOW" | "FAKE" | "CANARY" | "ACTIVE";
  status: string;
  external_effects: boolean;
  created_at: string;
};

export type EvaMcpPolicy = {
  id: string;
  server_key: string;
  tool_name: string;
  state_mode: "READ" | "COMMAND_ONLY" | "DENY";
  pii_mode: "DENY" | "MINIMIZE";
  timeout_ms: number;
  max_retries: number;
  enabled: boolean;
  required_capabilities: string[];
  allowed_agent_keys: string[];
};

type AgentFactorySnapshot = {
  agentVersions: EvaAgentVersion[];
  externalEffects: false;
};

type WorkflowStudioSnapshot = {
  workflows: EvaWorkflow[];
  versions: EvaWorkflowVersion[];
  runs: EvaWorkflowRun[];
  externalEffects: false;
};

type McpSnapshot = {
  policies: EvaMcpPolicy[];
  externalEffects: false;
};

export function useEvaAgentFactory(empresaId?: string | null) {
  const queryClient = useQueryClient();
  const snapshot = useQuery({
    queryKey: ["eva-agent-factory", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<AgentFactorySnapshot>("eva_agent_factory_snapshot", { p_empresa_id: empresaId }),
  });
  const createVersion = useMutation({
    mutationFn: (input: {
      productId?: string | null;
      agentKey: string;
      name: string;
      modelKey?: string | null;
      promptHash: string;
      promptSourceRef?: string | null;
      customerFacing: boolean;
      requiredCapabilities?: string[];
      allowedTools?: string[];
      config?: Record<string, unknown>;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc<Record<string, unknown>>("eva_agent_version_create", {
        p_empresa_id: empresaId,
        p_product_id: input.productId ?? null,
        p_agent_key: input.agentKey,
        p_name: input.name,
        p_model_key: input.modelKey ?? null,
        p_prompt_hash: input.promptHash,
        p_prompt_source_ref: input.promptSourceRef ?? null,
        p_config: input.config ?? {},
        p_required_capabilities: input.requiredCapabilities ?? [],
        p_allowed_tools: input.allowedTools ?? [],
        p_customer_facing: input.customerFacing,
      });
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["eva-agent-factory", empresaId] }),
    onError: (error: unknown) =>
      toast.error(describeError(error, "Não foi possível salvar o agente. Tente de novo.")),
  });
  const transition = useMutation({
    mutationFn: (input: { id: string; status: string; reason: string }) =>
      rpc<Record<string, unknown>>("eva_agent_version_transition", {
        p_agent_version_id: input.id,
        p_target_status: input.status,
        p_reason: input.reason,
      }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["eva-agent-factory", empresaId] }),
    onError: (error: unknown) =>
      toast.error(describeError(error, "Não foi possível salvar o agente. Tente de novo.")),
  });
  return {
    query: {
      ...snapshot,
      data: snapshot.data?.agentVersions ?? [],
    },
    createVersion,
    transition,
  };
}

export function useEvaWorkflowStudio(empresaId?: string | null) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ["eva-workflow-studio", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<WorkflowStudioSnapshot>("eva_workflow_studio_snapshot", { p_empresa_id: empresaId }),
  });
  const createVersion = useMutation({
    mutationFn: (input: {
      workflowKey: string;
      name: string;
      description?: string;
      definition: Record<string, unknown>;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc<Record<string, unknown>>("eva_workflow_version_create", {
        p_empresa_id: empresaId,
        p_product_id: null,
        p_workflow_key: input.workflowKey,
        p_name: input.name,
        p_description: input.description ?? null,
        p_definition: input.definition,
      });
    },
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["eva-workflow-studio", empresaId] }),
  });
  const publish = useMutation({
    mutationFn: (input: { versionId: string; status: string; reason: string }) =>
      rpc<Record<string, unknown>>("eva_workflow_version_publish", {
        p_version_id: input.versionId,
        p_target_status: input.status,
        p_reason: input.reason,
      }),
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["eva-workflow-studio", empresaId] }),
  });
  const run = useMutation({
    mutationFn: (input: { versionId: string; mode: "SHADOW" | "FAKE" | "CANARY" | "ACTIVE" }) =>
      rpc<Record<string, unknown>>("eva_workflow_run_start", {
        p_workflow_version_id: input.versionId,
        p_mode: input.mode,
        p_input: {},
      }),
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["eva-workflow-studio", empresaId] }),
  });
  return { query, createVersion, publish, run };
}

export function useEvaMcpPolicies(empresaId?: string | null) {
  const queryClient = useQueryClient();
  const snapshot = useQuery({
    queryKey: ["eva-mcp-policies", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () => rpc<McpSnapshot>("eva_mcp_control_snapshot", { p_empresa_id: empresaId }),
  });
  const upsert = useMutation({
    mutationFn: (input: {
      serverKey: string;
      toolName: string;
      stateMode: "READ" | "COMMAND_ONLY" | "DENY";
      piiMode: "DENY" | "MINIMIZE";
      enabled: boolean;
      reason: string;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc<Record<string, unknown>>("eva_mcp_tool_policy_upsert", {
        p_empresa_id: empresaId,
        p_product_id: null,
        p_server_key: input.serverKey,
        p_tool_name: input.toolName,
        p_state_mode: input.stateMode,
        p_required_capabilities: [],
        p_allowed_agent_keys: [],
        p_pii_mode: input.piiMode,
        p_timeout_ms: 15000,
        p_max_retries: 1,
        p_enabled: input.enabled,
        p_reason: input.reason,
      });
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["eva-mcp-policies", empresaId] }),
  });
  return {
    query: {
      ...snapshot,
      data: snapshot.data?.policies ?? [],
    },
    upsert,
  };
}

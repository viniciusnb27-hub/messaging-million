import { useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { createRpcCaller } from "@/lib/eva/rpc";
import type { WorkMode } from "@/lib/eva/vender/contract";

/**
 * Cliente das RPCs novas da franquia (Trem 47 / F8). A tela da unidade usa o
 * cadastro completo; as demais (painel, comissão prevista, descontos, avisos)
 * ficam para a F5a ligar (ver f47-8.md).
 */
const rpc = createRpcCaller("eva_franquia_rpc_failed");

export const FLAG_FRANQUIA_SUPERVISOR_CADASTRA_VENDEDOR =
  "eva.franquia_supervisor_cadastra_vendedor";

export type FranquiaTipoContrato = "CLT" | "PJ" | "MEI";
export type FranquiaPapelMembro = "supervisor" | "vendedor";

export const TIPO_CONTRATO_FRANQUIA: Record<FranquiaTipoContrato, string> = {
  CLT: "CLT — salário + comissão só acima do gatilho",
  PJ: "Indicador PJ — mesma comissão, sem gatilho e sem salário",
  MEI: "Indicador MEI — mesma comissão, sem gatilho e sem salário",
};

export type CadastrarMembroFranquiaInput = {
  empresaId: string;
  businessUnitId: string;
  userId: string;
  papel: FranquiaPapelMembro;
  tipoContrato: FranquiaTipoContrato;
  disponivel: boolean;
  ativo: boolean;
  motivo: string;
  /** Modalidade (Interno, Home office, Externo). Só vai ao servidor quando preenchida: a coluna `work_mode` nasce na frente E2. */
  workMode?: WorkMode | null;
};

export function useCadastrarMembroFranquia() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (input: CadastrarMembroFranquiaInput) =>
      rpc<{ userId: string; papel: FranquiaPapelMembro }>("eva_franquia_membro_cadastrar", {
        p_empresa_id: input.empresaId,
        p_business_unit_id: input.businessUnitId,
        p_user_id: input.userId,
        p_papel: input.papel,
        p_tipo_contrato: input.tipoContrato,
        p_disponivel: input.disponivel,
        p_ativo: input.ativo,
        p_motivo: input.motivo,
        ...(input.workMode ? { p_work_mode: input.workMode } : {}),
      }),
    onSuccess: async (_result, input) => {
      await Promise.all(
        [
          "eva-revenda-workspace",
          "eva-revenda-team-performance",
          "eva-revenda-team-candidates",
          "eva-revenda-seller-commission",
        ].map((key) => queryClient.invalidateQueries({ queryKey: [key, input.empresaId] })),
      );
    },
  });
}

const FRANQUIA_ERROS: Record<string, string> = {
  franquia_equipe_desligada:
    "O cadastro completo da equipe (supervisor, indicador PJ e disponibilidade) ainda está desligado.",
  franquia_cadastro_incompleto: "Preencha papel, tipo de contrato, disponibilidade e o motivo.",
  franquia_sem_acesso: "Só o supervisor desta franquia ou a Diretoria pode fazer isto.",
  franquia_membro_em_outra_franquia: "Esta pessoa já está ativa em outra franquia.",
  franquia_membro_inelegivel:
    "Esta pessoa ainda não tem acesso de vendedor na empresa. Cadastre o login antes, em Usuários.",
  franquia_dono_protegido: "O dono da franquia continua supervisor e ativo.",
  franquia_auto_rebaixamento: "Você não pode pausar nem rebaixar a si mesmo.",
  franquia_sem_equipe: "Esta franquia ainda não tem equipe. Fale com a Diretoria.",
  franquia_nao_encontrada: "Franquia não encontrada. Atualize a tela.",
};

export function descreverErroFranquia(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(FRANQUIA_ERROS).find((key) => message.includes(key));
  return code ? FRANQUIA_ERROS[code] : "Não foi possível concluir a ação.";
}

export function cadastroCompletoDesligado(error: unknown) {
  return error instanceof Error && error.message.includes("franquia_equipe_desligada");
}

export type ConvidarVendedorFranquiaInput = {
  empresaId: string;
  businessUnitId: string;
  nome: string;
  email: string;
  celular: string;
  tipoContrato: FranquiaTipoContrato;
};

export type ConvidarVendedorFranquiaResultado =
  | { status: "linked"; userId: string }
  // "submitted": convite enviado OU e-mail indisponível; a resposta é a mesma de propósito.
  | { status: "submitted"; message: string }
  | { status: "neutral" | "already"; message: string };

/**
 * F50-U: a supervisora cadastra um vendedor novo da própria unidade. Usa a mesma edge da
 * Diretoria (admin-create-user, ação franchise-invite-seller); o papel é sempre vendedor,
 * não há senha (a pessoa recebe o convite de primeiro acesso) e quem decide é o banco.
 */
// supabase-js esconde o corpo JSON das respostas não-2xx em error.context.
async function edgeErrorMessage(error: unknown): Promise<string | null> {
  const context = (error as { context?: unknown } | null)?.context;
  if (typeof Response === "undefined" || !(context instanceof Response)) return null;
  try {
    const payload = (await context.clone().json()) as { error?: unknown };
    return typeof payload?.error === "string" && payload.error.trim() ? payload.error.trim() : null;
  } catch {
    return null;
  }
}

export function useConvidarVendedorFranquia() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (
      input: ConvidarVendedorFranquiaInput,
    ): Promise<ConvidarVendedorFranquiaResultado> => {
      const { data, error } = await supabase.functions.invoke("admin-create-user", {
        body: {
          action: "franchise-invite-seller",
          empresaId: input.empresaId,
          businessUnitId: input.businessUnitId,
          name: input.nome,
          email: input.email,
          phone: input.celular,
          contractType: input.tipoContrato,
        },
      });
      if (error) {
        const message = await edgeErrorMessage(error);
        throw new Error(message ?? "Não foi possível cadastrar o vendedor.");
      }
      const result = data as ConvidarVendedorFranquiaResultado | null;
      if (!result || typeof result.status !== "string") {
        throw new Error("Resposta inválida ao cadastrar o vendedor.");
      }
      return result;
    },
    onSuccess: async (result, input) => {
      if (result.status !== "submitted" && result.status !== "linked") return;
      await Promise.all(
        [
          "eva-revenda-workspace",
          "eva-revenda-team-performance",
          "eva-revenda-team-candidates",
          "eva-revenda-seller-commission",
        ].map((key) => queryClient.invalidateQueries({ queryKey: [key, input.empresaId] })),
      );
    },
  });
}

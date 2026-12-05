/**
 * Catálogo único de frases em português para os códigos de falha da Eva.
 *
 * O log guarda o código (`reason_code`, `event`) para filtrar e contar; o dono
 * lê a frase. Este arquivo é usado pelas Edges (campo `mensagem` do log) e pelas
 * telas Logs e Saúde dos sistemas. Não importa nada de Deno nem de React.
 *
 * Regras de escrita: português simples; diz o que aconteceu, por que e, quando
 * houver, o que fazer (`acao`). Nunca inclua dado pessoal (CPF, nome, telefone,
 * e-mail, token) nem valor de um registro: a frase vale para qualquer ocorrência.
 */

export type FailureMessage = {
  /** O que aconteceu e por quê, em uma frase. */
  texto: string;
  /** O que fazer, quando houver uma ação clara para o dono ou o suporte. */
  acao?: string;
};

/** Frases por código de motivo (`reason_code`). */
export const REASON_MESSAGES: Record<string, FailureMessage> = {
  // Genéricos
  unclassified: {
    texto: "Houve uma falha que o sistema ainda não sabe explicar.",
    acao: "Abra o log da função e procure pelo horário da ocorrência.",
  },
  unexpected: { texto: "Aconteceu um erro inesperado dentro da função." },
  unhandled_exception: {
    texto: "A função parou por um erro que não estava previsto.",
    acao: "Acione o suporte técnico com o horário e o nome da função.",
  },
  database_error: {
    texto: "Não consegui falar com o banco de dados agora.",
    acao: "Se continuar por mais de alguns minutos, acione o suporte técnico.",
  },
  timeout: {
    texto: "O serviço externo demorou demais para responder e a tentativa foi cancelada.",
    acao: "Aguarde: o sistema tenta de novo sozinho. Se repetir, avise o suporte.",
  },
  aborted: { texto: "A tentativa foi cancelada antes de terminar." },
  rate_limited: {
    texto: "Muitas tentativas seguidas em pouco tempo; o sistema bloqueou por segurança.",
    acao: "Espere alguns minutos e tente de novo.",
  },
  missing_configuration: {
    texto: "A função está sem uma configuração obrigatória (chave ou endereço do serviço).",
    acao: "Peça ao suporte para conferir as configurações da função.",
  },
  method_not_allowed: { texto: "Chegou uma chamada de um tipo que esta função não aceita." },
  invalid_json: { texto: "Chegou uma chamada com o conteúdo ilegível; foi recusada." },
  body_limit: { texto: "Chegou uma chamada grande demais; foi recusada." },
  payload_too_large: { texto: "Chegou uma chamada grande demais; foi recusada." },
  required_fields_missing: {
    texto: "A chamada veio sem algum dado obrigatório e foi recusada.",
  },
  internal_auth_required: {
    texto: "Alguém tentou chamar uma rotina interna sem a credencial interna.",
    acao: "Se não foi o sistema, ignore: a chamada foi recusada.",
  },

  // Asaas
  invalid_webhook_auth: {
    texto: "O Asaas enviou um aviso com a senha de autenticação errada e ele foi recusado.",
    acao: "Confira se o token do webhook no Asaas é o mesmo cadastrado na Eva.",
  },
  invalid_webhook: { texto: "O aviso recebido não tem autenticação válida e foi recusado." },
  webhook_auth_unavailable: {
    texto: "Não consegui validar o aviso recebido porque o banco não respondeu.",
    acao: "O provedor reenvia sozinho. Se repetir, acione o suporte técnico.",
  },

  // LSX
  lsx_outcome_unknown: {
    texto:
      "Não sei se a LSX ativou o paciente: a resposta dela não chegou ou veio incompleta. O pagamento já foi confirmado.",
    acao: "Aguarde a nova tentativa automática ou use Reenviar cadastro para a LSX na ficha do paciente.",
  },
  trial_unknown: {
    texto: "Não sei se a LSX liberou o teste do paciente: a resposta dela não chegou.",
    acao: "Aguarde a nova tentativa automática antes de reenviar.",
  },
  paid_sync_unknown: {
    texto: "Não sei se a LSX registrou o plano pago do paciente: a resposta dela não chegou.",
    acao: "Aguarde a nova tentativa automática ou use Reenviar cadastro para a LSX.",
  },
  previous_attempt_unknown: {
    texto: "A tentativa anterior com a LSX terminou sem resposta; não repeti para não duplicar.",
    acao: "Aguarde a conferência automática ou peça ao suporte para conferir na LSX.",
  },
  reused_session_fields_missing: {
    texto: "A sessão de emergência anterior está incompleta e não pôde ser reaproveitada.",
    acao: "Peça um novo acesso de emergência ao paciente.",
  },

  // WhatsApp / UAZAPI
  no_sender_device: {
    texto: "Não há um chip de WhatsApp disponível para enviar este aviso.",
    acao: "Conecte um chip em Chips e integrações.",
  },
  agent_device_missing: {
    texto: "O agente não tem chip de WhatsApp ligado, então a mensagem não saiu.",
    acao: "Escolha um chip para o agente na tela de Agentes.",
  },
  agent_prompt_missing: {
    texto: "O agente está sem instruções (prompt) e por isso não respondeu.",
    acao: "Preencha as instruções do agente na tela de Agentes.",
  },
  agent_not_visible: { texto: "Você não tem acesso a este agente, então o envio foi recusado." },
  contact_unavailable: { texto: "O contato não está disponível para receber mensagem." },
  openai_rate_limited: {
    texto: "O provedor de IA limitou as respostas por excesso de uso; a resposta não foi gerada.",
    acao: "Aguarde alguns minutos. Se repetir, confira o limite da conta de IA.",
  },
  empty_response: { texto: "A IA devolveu uma resposta vazia e nada foi enviado ao cliente." },

  // Login e portal do paciente
  profile_suspended: {
    texto: "O acesso desta pessoa está suspenso e o login foi recusado.",
    acao: "Reative o usuário em Usuários, se a suspensão foi engano.",
  },
  identifier_format: { texto: "O CPF ou telefone digitado está em formato inválido." },
  otp_pepper_missing: {
    texto: "O servidor está sem a chave que protege o código do paciente; o código não foi usado.",
    acao: "Confira a configuração da Edge Function (service role ou EVA_PATIENT_OTP_PEPPER).",
  },
  password_matches_identity: {
    texto:
      "A nova senha é igual ao CPF, telefone ou e-mail do paciente e foi recusada; o código continua valendo.",
  },
  notice_id_invalid: { texto: "O aviso ao paciente tem um identificador inválido e foi ignorado." },

  // PIX
  replay_receipt_mismatch: {
    texto: "O comprovante do PIX guardado não bate com o pedido; não reenviei o QR Code.",
    acao: "Gere uma nova cobrança PIX para o paciente.",
  },
  provider_receipt_missing: {
    texto: "O Asaas não devolveu o recibo da cobrança PIX, então não sei se ela foi criada.",
    acao: "Confira a cobrança no Asaas antes de gerar outra, para não cobrar em duplicidade.",
  },
  cpf_redaction_failed: {
    texto:
      "Não consegui ocultar o CPF antes de enviar o texto à IA; a resposta foi barrada por segurança.",
  },
};

/** Frases por prefixo de motivo (os que o código monta com `prefixedReason`). */
export const REASON_PREFIX_MESSAGES: Record<string, FailureMessage> = {
  rpc_error: { texto: "O banco recusou ou não conseguiu executar a operação." },
  rpc: { texto: "O banco recusou ou não conseguiu executar a operação." },
  exception: { texto: "A operação parou por um erro inesperado." },
  provider: {
    texto: "O provedor de pagamento (Asaas) respondeu com erro ou não respondeu.",
    acao: "Confira a cobrança no Asaas antes de tentar de novo.",
  },
  pix_read: {
    texto: "Não consegui ler o PIX já gerado para este pedido.",
    acao: "Tente de novo; se falhar, gere uma nova cobrança.",
  },
  replay: { texto: "Não consegui reaproveitar o PIX já gerado; ele não foi reenviado." },
  claim: { texto: "Outra tentativa já está tratando este pedido; esta foi pulada." },
  send: {
    texto: "O WhatsApp não aceitou o envio da mensagem.",
    acao: "Confira se o chip está conectado em Chips e integrações.",
  },
  auth: { texto: "A chamada não passou na autenticação e foi recusada." },
  notice_claim_error: { texto: "Não consegui reservar o aviso ao paciente para enviar." },
  notice_finish_error: { texto: "O aviso foi enviado, mas não consegui marcá-lo como concluído." },
  trial_claim_error: { texto: "Não consegui reservar a liberação do teste do paciente." },
  claim_error: { texto: "Não consegui reservar o acesso de emergência do paciente." },
  http: { texto: "O serviço externo respondeu com erro." },
};

/** Frases por evento, usadas quando o motivo não está no catálogo. */
export const EVENT_MESSAGES: Record<string, FailureMessage> = {
  asaas_webhook_rejected: { texto: "Um aviso do Asaas foi recusado." },
  asaas_inbox_worker_rejected: {
    texto: "A rotina que processa avisos do Asaas recusou uma chamada.",
  },
  asaas_inbox_clinic_sync_unknown: {
    texto: "O pagamento chegou do Asaas, mas a LSX não confirmou a ativação do paciente.",
    acao: "Aguarde a nova tentativa automática ou use Reenviar cadastro para a LSX.",
  },
  auth_login_refused: { texto: "Um login foi recusado." },
  auth_login_unavailable: { texto: "O login ficou indisponível por falta de configuração." },
  patient_account_lookup_refused: { texto: "A busca de conta do paciente foi recusada." },
  patient_account_lookup_failed: { texto: "A busca de conta do paciente falhou." },
  patient_account_lookup_unavailable: { texto: "A busca de conta do paciente está indisponível." },
  patient_password_recovery_start_failed: {
    texto: "Não consegui iniciar a recuperação de senha do paciente.",
    acao: "Peça ao paciente para tentar de novo em alguns minutos.",
  },
  patient_auth_sms_whatsapp_send_failed: {
    texto: "Não consegui enviar o código de acesso ao paciente pelo WhatsApp.",
    acao: "Confira se o chip está conectado e peça um novo código.",
  },
  patient_auth_notice_whatsapp_send_failed: {
    texto: "Não consegui enviar o aviso de acesso ao paciente pelo WhatsApp.",
    acao: "Confira se o chip está conectado em Chips e integrações.",
  },
  patient_auth_notice_rejected: { texto: "Um aviso de acesso ao paciente foi recusado." },
  patient_auth_notice_failed: { texto: "Um aviso de acesso ao paciente falhou." },
  patient_auth_notice_skipped: { texto: "Um aviso de acesso ao paciente não foi enviado." },
  patient_plan_checkout_pix_unavailable: {
    texto: "Não consegui mostrar o PIX do plano ao paciente.",
    acao: "Peça para o paciente tentar de novo; se repetir, gere nova cobrança.",
  },
  patient_plan_checkout_pix_replay_skipped: {
    texto: "O PIX já gerado não foi reenviado ao paciente.",
  },
  patient_plan_checkout_outcome_unknown: {
    texto: "Não sei se a cobrança PIX do plano foi criada no Asaas.",
    acao: "Confira no Asaas antes de gerar outra cobrança.",
  },
  clinic_trial_unknown_record_failed: {
    texto: "Não consegui anotar que o teste do paciente na LSX ficou sem resposta.",
  },
  clinic_paid_sync_unknown_record_failed: {
    texto: "Não consegui anotar que o plano pago na LSX ficou sem resposta.",
  },
  clinic_emergency_unknown_record_failed: {
    texto: "Não consegui anotar que o acesso de emergência ficou sem resposta.",
  },
  clinic_trial_pending: { texto: "O teste do paciente na LSX ainda está pendente de confirmação." },
  clinic_paid_pending: { texto: "O plano pago na LSX ainda está pendente de confirmação." },
  clinic_emergency_pending: {
    texto: "O acesso de emergência ainda está pendente de confirmação.",
  },
  clinic_trial_claim_failed: {
    texto: "Não consegui reservar o teste do paciente para enviar à LSX.",
  },
  clinic_emergency_claim_failed: { texto: "Não consegui reservar o acesso de emergência." },
  clinic_emergency_claim_invalid: { texto: "O acesso de emergência reservado está incompleto." },
  process_message_refused: { texto: "A resposta automática ao cliente não foi gerada." },
  process_message_llm_failed: { texto: "A IA falhou ao responder o cliente." },
  process_message_context_unavailable: {
    texto: "Não consegui montar o contexto da conversa para a IA.",
  },
  manual_send_refused: { texto: "O envio manual de mensagem foi recusado." },
  manual_media_refused: { texto: "O envio manual de mídia foi recusado." },
  webhook_auth_verification_failed: {
    texto: "Não consegui conferir a senha de um aviso recebido porque o banco não respondeu.",
    acao: "O provedor reenvia sozinho. Se repetir, acione o suporte técnico.",
  },
  edge_function_error: { texto: "Uma função do servidor parou por erro interno." },
  edge_function_rejected: { texto: "Uma função do servidor recusou uma chamada." },
};

export type FailureDescription = FailureMessage & {
  /** `false` quando caiu na frase genérica: falta cadastrar o código no catálogo. */
  conhecido: boolean;
};

const GENERIC: FailureMessage = REASON_MESSAGES.unclassified;

function byPrefix(reason: string): FailureMessage | undefined {
  const parts = reason.split("_");
  for (let size = parts.length - 1; size >= 1; size -= 1) {
    const found = REASON_PREFIX_MESSAGES[parts.slice(0, size).join("_")];
    if (found) return found;
  }
  return undefined;
}

/** Frase em português para um código de falha: motivo, depois evento, depois prefixo. */
export function describeFailure(reason: string, event?: string): FailureDescription {
  const found =
    REASON_MESSAGES[reason] ?? (event ? EVENT_MESSAGES[event] : undefined) ?? byPrefix(reason);
  return found ? { ...found, conhecido: true } : { ...GENERIC, conhecido: false };
}

/** Frase pronta para o log: `texto` + ação, quando houver. */
export function failureSentence(reason: string, event?: string): string {
  const { texto, acao } = describeFailure(reason, event);
  return acao ? `${texto} ${acao}` : texto;
}

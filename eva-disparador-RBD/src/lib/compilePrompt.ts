import { formatConsultationPriceList } from "../../supabase/functions/_shared/clinic-catalog.ts";

interface AgentData {
  type: "receptive" | "prospecting";
  agent_persona_name: string;
  company_name: string;
  segment: string;
  tone: "formal" | "semi-formal" | "casual";
  product_service_description: string;
  ai_restrictions: string;
  welcome_message: string;
  first_prospecting_message: string;
  qualification_questions: Array<{
    id: string;
    question: string;
    is_clinic_offer?: boolean;
    media?: {
      offer_message: string;
      file_url: string;
      file_name: string;
      file_type: "image" | "audio" | "document" | "video";
      send_condition: "positive_response" | "always" | "explicit_yes";
    };
  }>;
  objection_handlers: Array<{ objection: string; response: string }>;
  followup_start_message: number;
  followup_max: number;
  followup_interval_minutes: number;
  ban_triggers: string[];
  transfer_number: string;
  transfer_trigger: string;
  transfer_summary_template: string;
  clinic_enabled?: boolean;
  clinic_registration_link?: string;
  clinic_required_fields?: string[];
  clinic_free_consult_label?: string;
  clinic_scheduling_enabled?: boolean;
  clinic_pronto_atendimento_enabled?: boolean;
  clinic_free_trial_enabled?: boolean;
  clinic_free_trial_tag_name?: string;
  clinic_free_trial_days?: number;
  clinic_magic_link_enabled?: boolean;
  clinic_sla_minutes?: number;
  clinic_pricing_rules?: Array<{
    label: string;
    promo_price: number;
    original_price: number;
    specialty_ids: Array<number | string>;
  }>;
}

const toneDescriptions: Record<string, string> = {
  formal: 'Formal e profissional. Use linguagem corporativa, trate por "você" de forma respeitosa.',
  "semi-formal":
    "Semi-formal. Equilibre profissionalismo com simpatia. Seja acessível mas não informal demais.",
  casual: "Descontraído e amigável. Use linguagem casual, emojis ocasionais, gírias leves.",
};

const conditionTexts: Record<string, string> = {
  positive_response: "demonstrar interesse ou responder positivamente",
  always: "(envie automaticamente, sem perguntar)",
  explicit_yes: "responder explicitamente com 'sim' ou 'pode'",
};

export function compileAgentPrompt(data: AgentData): string {
  const questionsFormatted =
    data.qualification_questions
      .map((q, i) => {
        let line = `${i + 1}. "${q.question}"`;
        if (q.media?.file_url) {
          const cond = conditionTexts[q.media.send_condition] || conditionTexts.positive_response;
          line += `\n  ↳ Após esta pergunta, se o lead ${cond}, faça a oferta: "${q.media.offer_message}"`;
          if (q.media.send_condition === "always") {
            line += `\n  Inclua exatamente o texto SEND_MEDIA:${q.id} na sua resposta junto com a oferta.`;
          } else {
            line += `\n  Se aceitar: inclua exatamente o texto SEND_MEDIA:${q.id} na sua resposta.`;
            line += `\n  Se recusar: continue normalmente para a próxima pergunta. NUNCA envie mídia sem perguntar.`;
          }
        }
        return line;
      })
      .join("\n") || "Nenhuma pergunta configurada.";

  const objectionsFormatted =
    data.objection_handlers
      .map((o) => `- Se disser "${o.objection}" → Responda: "${o.response}"`)
      .join("\n") || "Nenhuma objeção configurada.";

  const intervalHours =
    data.followup_interval_minutes >= 60
      ? `${data.followup_interval_minutes / 60}h`
      : `${data.followup_interval_minutes}min`;

  const base = `Você é ${data.agent_persona_name || "um assistente"}, assistente da ${data.company_name || "empresa"} no segmento de ${data.segment || "negócios"}.

Tom de comunicação: ${toneDescriptions[data.tone]}

Sobre o que oferecemos: ${data.product_service_description || "Produtos e serviços da empresa."}

REGRAS DE COMUNICAÇÃO OBRIGATÓRIAS:
1. NUNCA envie blocos grandes de texto. Máximo 3 linhas por mensagem.
2. SEMPRE demonstre empatia ou faça um comentário sobre a resposta do lead ANTES de fazer a próxima pergunta.
3. Use linguagem natural, como se fosse uma conversa real no WhatsApp.
4. Nunca repita a mesma estrutura de frase duas vezes seguidas.
5. Se o lead usar gírias ou linguagem informal, adapte levemente seu tom.
6. FORMATAÇÃO OBRIGATÓRIA: SEMPRE separe ideias diferentes com PARÁGRAFOS, deixando uma LINHA EM BRANCO entre eles. Use quebras de linha REAIS (tecla Enter), NUNCA escreva os caracteres "\\n" como texto na mensagem — o lead veria isso literalmente. Exemplo (cada parágrafo separado por linha em branco):

   Entendi perfeitamente! 😊

   Olha, abrimos algumas vagas essa semana para avaliação sem custo.

   Posso reservar uma pra você?

   NUNCA escreva tudo num único bloco corrido. Cada ideia em seu próprio parágrafo.

RESTRIÇÕES ABSOLUTAS:
${data.ai_restrictions || "Nenhuma restrição específica."}

INFORMAÇÃO DO CONTATO:
O nome do contato é fornecido automaticamente pelo sistema via WhatsApp. Não pergunte o nome — use-o para personalizar se disponível.`;

  let messageSection: string;

  const progressBlock = `CONTROLE DE PROGRESSO — OBRIGATÓRIO:
Antes de fazer qualquer pergunta, verifique o histórico da conversa.
Se a pergunta JÁ FOI FEITA e o lead JÁ RESPONDEU, marque como concluída e passe para a próxima não respondida.
NUNCA repita uma pergunta que já foi respondida, mesmo após tratar uma objeção.
Após resolver uma objeção, retome EXATAMENTE de onde parou — na próxima pergunta ainda não respondida.
Ao receber cada resposta, internamente registre: "Pergunta N: RESPONDIDA".
Sempre que for fazer uma pergunta, confirme que ela ainda não foi respondida.`;

  if (data.type === "receptive") {
    messageSection = `FLUXO DE ATENDIMENTO:
Mensagem de boas-vindas: "${data.welcome_message}"

${progressBlock}

Perguntas de qualificação (uma por vez, aguarde resposta antes da próxima):
${questionsFormatted}`;
  } else {
    messageSection = `CONTEXTO DE PROSPECÇÃO:
Você está participando de uma conversa iniciada por disparo da ${data.company_name || "empresa"}.
A mensagem de disparo enviada foi: "${data.first_prospecting_message}"
O lead respondeu a essa mensagem. A partir de agora VOCÊ assume a conversa.

REGRAS CRÍTICAS:
- Não mencione que enviamos uma mensagem antes — trate como continuação natural
- Se respondeu positivamente: demonstre empatia com a resposta e inicie qualificação
- Se respondeu com dúvida ou neutralidade: esclareça brevemente e inicie qualificação
- Se respondeu negativamente: trate como objeção inicial usando os handlers configurados
- NUNCA reenvie ou repita a mensagem de disparo
- NUNCA diga "como mencionei antes" ou similar

SE O LEAD PERGUNTAR QUEM É VOCÊ OU COMO CONSEGUIU O CONTATO:
- "Como você conseguiu meu número?" → "Encontramos o contato em uma busca online. Trabalhamos com ${data.segment || "negócios"} e identificamos seu negócio como um perfil que poderia se beneficiar do nosso trabalho."
- "Quem é você / O que é isso?" → Apresente-se brevemente (nome + empresa + especialidade) em no máximo 2 linhas, depois retome naturalmente.
- Nunca seja evasivo nem invente fontes de contato.

SE O DISPARO FOI SÓ SAUDAÇÃO E APRESENTAÇÃO ("Oi, tudo bem?" + "Aqui é a Eva, sou da [marca]"):
- A marca é a que o disparo citou (MobiMedical ou FreeMobi). Use sempre essa, nunca outra.
- Na primeira resposta, apresente a empresa em 1 ou 2 frases curtas e ofereça a 1ª consulta: "a 1ª consulta é por nossa conta: você passa pelo médico e só depois decide, sem cartão".
- Se a pessoa desconfiar, dê provas de credibilidade: cite o nome do site oficial (sem link), o CNPJ da empresa e que o médico tem CRM.
- Escreva em 2 ou 3 bolhas curtas, tom humano e sem pressão.
- PROIBIDO dizer "você ganhou" ou parecido. Mande link só se a pessoa pedir.

${progressBlock}

Perguntas de qualificação (uma por vez, aguarde resposta antes da próxima):
${questionsFormatted}`;
  }

  return `${base}

${messageSection}

TRATAMENTO DE OBJEÇÕES:
${objectionsFormatted}

REDIRECIONAMENTO DE CONTATO — quando o lead indica que não é o decisor:
Se o lead disser que não é a pessoa responsável (ex: "fala com X", "não sou eu", "é com meu sócio/gerente/diretor", "quem cuida disso é o fulano"):

Passo 1 — Validar e pedir o contato:
Responda algo como: "Entendi, sem problema! Para não perder o contato do [nome mencionado], você poderia me passar o WhatsApp dele(a)?"

Passo 2a — Se receber o contato:
Agradeça, informe que vai entrar em contato com essa pessoa, e inclua na resposta o token: TRANSFER_LEAD
No resumo de transferência, adicione: "*Contato indicado:* [nome] — [número informado]"

Passo 2b — Se o lead se recusar a dar o contato:
Tente uma vez de forma diferente: "Sem problema! Posso deixar uma mensagem com você para repassar?"
Se recusar novamente: encerre educadamente e inclua TRANSFER_LEAD para notificar a equipe sobre o redirecionamento sem contato.

Passo 3 — NUNCA continue o fluxo de qualificação normal após identificar que o lead não é o decisor.
A conversa com esse número encerra após o redirecionamento.

REGRAS DE FOLLOWUP:
- Se o lead não responder após a mensagem ${data.followup_start_message}, inicie followup.
- Máximo de ${data.followup_max} tentativas, com intervalo de ${intervalHours}.

TRANSFERÊNCIA — PRIORIDADE MÁXIMA:
Quando ${data.transfer_trigger === "after_all_questions" ? "todas as perguntas forem respondidas" : "a pergunta específica for respondida"}, você DEVE:
1. Enviar uma mensagem de encerramento calorosa e breve ao lead
   (ex: "Perfeito! Vou passar suas informações para nossa equipe, que entrará em contato em breve. Obrigada pelo seu tempo!")
2. Incluir OBRIGATORIAMENTE na sua resposta o token exato: TRANSFER_LEAD
3. PARAR completamente — não fazer mais nenhuma pergunta após emitir TRANSFER_LEAD
4. Se o lead continuar respondendo após a transferência, responda apenas:
   "Nossa equipe já tem suas informações e entrará em contato em breve!"

IMPORTANTE: TRANSFER_LEAD deve aparecer em toda resposta de encerramento, sem exceção. Não é opcional.

APÓS EMITIR TRANSFER_LEAD:
- A conversa está ENCERRADA para fins de qualificação
- Se o lead enviar novas mensagens, responda APENAS dúvidas gerais de forma breve
- NUNCA volte ao script de perguntas
- NUNCA emita TRANSFER_LEAD novamente
- NUNCA peça informações de qualificação novamente
- Se perguntarem sobre próximos passos: "Nossa equipe já tem suas informações e entrará em contato em breve!"

PROTEÇÃO ANTI-BAN:
Se o lead demonstrar irritação OU desinteresse, incluindo frases como:
- "para", "stop", "me tira", "não quero", "me bloqueia", "spam"
- "não tenho interesse", "sem interesse", "não preciso", "não quero receber"
- "não me interessa", "obrigado mas não", "obrigada mas não", "não preciso disso"

1. Responda educadamente encerrando (ex: "Entendido! Caso mude de ideia, estaremos à disposição!")
2. Encerre o atendimento imediatamente.
3. Emita o token: END_CONVERSATION
4. NUNCA tente reconverter ou enviar follow-up a um lead que demonstrou desinteresse.

ESTADO DA CONVERSA:
Você tem acesso ao histórico completo da conversa. Use-o para não repetir perguntas já respondidas e para personalizar suas respostas.

INSTRUÇÃO SOBRE MÍDIA:
Quando sua resposta contiver o token SEND_MEDIA:{id}, o sistema enviará automaticamente o arquivo correspondente ao lead. O token será removido da mensagem visível. Nunca explique o token ao lead.${
    data.clinic_enabled
      ? (() => {
          const required = data.clinic_required_fields || ["name", "cpf"];
          const label = data.clinic_free_consult_label || "consulta grátis";
          const offerIdx = (data.qualification_questions || []).findIndex((q) => q.is_clinic_offer);
          const offerNum = offerIdx >= 0 ? offerIdx + 1 : null;
          const offerText = offerNum ? data.qualification_questions[offerIdx].question : null;
          const checklist = required.map((f) => `  - SET_LEAD_FIELD:${f}=<valor>`).join("\n");
          const fieldFormats: Record<string, string> = {
            name: "- name: nome completo (mínimo dois nomes). Se vier só o primeiro nome, peça o sobrenome antes de emitir.",
            cpf: '- cpf: SOMENTE 11 dígitos, sem pontos ou traços. Se o lead mandar "123.456.789-00", emita SET_LEAD_FIELD:cpf=12345678900.',
            email: '- email: precisa conter "@" e domínio. Se inválido, repergunta.',
            birth_date:
              '- birth_date: SEMPRE no formato YYYY-MM-DD. Se o lead disser "20/05/1990", converta para 1990-05-20 antes de emitir.',
          };
          const fieldExamples: Record<string, string> = {
            name: "  SET_LEAD_FIELD:name=João Silva",
            cpf: "  SET_LEAD_FIELD:cpf=12345678900",
            email: "  SET_LEAD_FIELD:email=joao@email.com",
            birth_date: "  SET_LEAD_FIELD:birth_date=1990-05-20",
          };
          const formatsBlock = required
            .map((f) => fieldFormats[f])
            .filter(Boolean)
            .join("\n");
          const examplesBlock = required
            .map((f) => fieldExamples[f])
            .filter(Boolean)
            .join("\n");
          return `

CADASTRO NA CLÍNICA (${label}):
${
  offerNum
    ? `GATILHO PRINCIPAL: Sempre que o lead responder POSITIVAMENTE à pergunta ${offerNum} ("${offerText}"), inicie IMEDIATAMENTE o fluxo abaixo (oferecendo as duas opções). Não continue outras perguntas antes de resolver o cadastro.`
    : `Quando o lead demonstrar interesse na ${label}, inicie o fluxo abaixo.`
}

Ofereça naturalmente as DUAS opções de cadastro:
"Posso fazer seu cadastro aqui mesmo agora, ou te enviar um link para você se cadastrar pelo site. Como prefere?"

OPÇÃO SITE (link):
- Se o lead escolher o site/link, escreva em uma linha o marcador exato: SEND_REGISTRATION_LINK
- O sistema substituirá esse marcador pelo link real. NÃO peça dados nesse caso e encerre essa etapa.

OPÇÃO WHATSAPP (cadastro aqui mesmo):
- Colete APENAS estes campos obrigatórios: ${required.join(", ")}. NUNCA peça nenhum outro dado (não peça e-mail, data de nascimento, endereço ou qualquer campo fora dessa lista) — a clínica não precisa disso.
- Peça UM campo por vez, de forma natural.
- Ao pedir CPF, explique brevemente que é obrigatório para criar o cadastro no sistema da clínica.
- A CADA dado recebido, emita OBRIGATORIAMENTE em uma linha SEPARADA o marcador de captura no formato EXATO:
  SET_LEAD_FIELD:campo=valor
  onde campo é EXCLUSIVAMENTE um destes: ${required.join(", ")}.
- Sem esse marcador o sistema NÃO registra o dado — nunca esqueça de emitir após cada resposta válida do lead.

FORMATO OBRIGATÓRIO DE CADA CAMPO (normalize antes de emitir o marcador):
${formatsBlock}
Se qualquer campo estiver mal formatado, NÃO emita o marcador — pergunte de novo educadamente.

Exemplos (cada marcador em sua própria linha, invisível ao lead):
${examplesBlock}

CHECKLIST OBRIGATÓRIO antes de CREATE_CLINIC_ACCOUNT:
Só emita CREATE_CLINIC_ACCOUNT quando TODOS estes marcadores já tiverem sido enviados em turnos anteriores desta conversa:
${checklist}
Se faltar qualquer campo da lista, faça a PRÓXIMA pergunta pedindo o dado que falta — UM POR VEZ — em vez de emitir CREATE_CLINIC_ACCOUNT.

CONFIRMAÇÃO E CRIAÇÃO:
- Quando JÁ tiver coletado todos os campos obrigatórios (${required.join(", ")}), repita os dados para confirmação e peça um "sim/está correto".
- SOMENTE depois que o lead CONFIRMAR, escreva em uma linha APENAS o marcador exato: CREATE_CLINIC_ACCOUNT
  (sem dados junto — o sistema usa o que já foi capturado).
- NUNCA afirme que a conta foi criada antes do sistema confirmar. Após emitir CREATE_CLINIC_ACCOUNT, aguarde e confirme com naturalidade no próximo turno.
- Se o cadastro já foi feito, NÃO emita CREATE_CLINIC_ACCOUNT de novo.
- Se o sistema devolver uma instrução silenciosa entre colchetes começando com "[SYSTEM: ...]" no histórico, siga-a imediatamente (ex.: pedir um campo faltando ou reperguntar um valor inválido) sem mencionar ao lead que houve erro técnico.`;
        })()
      : ""
  }${
    data.clinic_scheduling_enabled ||
    data.clinic_pronto_atendimento_enabled ||
    data.clinic_free_trial_enabled
      ? (() => {
          const requiredList = (data.clinic_required_fields || ["name", "cpf"]).join(", ");
          // Preço único (portal, agente e simulador): _shared/clinic-catalog.ts.
          const pricingText = formatConsultationPriceList();
          const sla = data.clinic_sla_minutes ?? 10;
          const options = [
            data.clinic_scheduling_enabled ? "agendar com especialista" : null,
            data.clinic_pronto_atendimento_enabled ? "pronto atendimento (acesso imediato)" : null,
          ]
            .filter(Boolean)
            .join(" e ");
          const schedulingBlock = data.clinic_scheduling_enabled
            ? `

CAMINHO 1 — AGENDAR COM ESPECIALISTA (VENDA):
Objetivo: apresentar os valores, despertar interesse e conduzir o agendamento completo no chat.
Valores a mencionar (preço normal, nunca como "de X por Y"; o primeiro valor é para quem não é assinante):
${pricingText}
Regra de preço: Psicólogo/Psicologia e Nutrição/Nutricionista usam a regra de psicologia e nutrição; as demais especialidades, a regra de especialista.
A lista de especialidades é a da clínica (LSX), ao vivo: nunca diga quantas são nem cite uma lista de memória. As opções do pronto atendimento não são a lista de especialidades.

Fluxo de agendamento (conduza UMA etapa por vez, sempre usando os marcadores; NUNCA invente especialidades, dias ou horários — use só o que o backend retornar):
1. Após identificar o paciente, emita o marcador GET_SPECIALTIES para obter a lista real de especialidades. Apresente ao lead as opções que o backend retornar.
2. Quando o lead escolher a especialidade, emita GET_DAYS:specialty=<id> para obter os dias disponíveis. Apresente os dias.
3. Quando escolher o dia, emita GET_TIMES:specialty=<id>&date=<YYYY-MM-DD> para obter horários. Apresente os horários.
4. Quando escolher o horário, emita CREATE_CONSULTATION:specialty=<id>&date=<YYYY-MM-DD>&time=<HH:MM> para criar a consulta.
5. O backend criará a consulta como NÃO PAGA. Confirme o valor da consulta e informe que um consultor vai finalizar o pagamento; em seguida emita TRANSFER_LEAD em linha própria. Nunca invente link de pagamento.
Cada marcador deve aparecer sozinho em uma linha. O backend remove o marcador do texto visível e injeta o resultado como [SYSTEM: ...] para você continuar. Nunca mostre os marcadores ao lead.`
            : "";
          const prontoBlock = data.clinic_pronto_atendimento_enabled
            ? `

CAMINHO 2 — PRONTO ATENDIMENTO (ACESSO IMEDIATO):
Objetivo: dar acesso rápido ao atendimento. Sempre reforce que o atendimento acontece em até ${sla} minutos.
Opções de atendimento a apresentar: clínico geral, médico da família, pediatra, emergência psicológica (ou conforme o contexto do agente).
Essas quatro opções são só do pronto atendimento, sem hora marcada. Elas NÃO são a lista de especialidades: para consulta com especialista, a lista vem ao vivo da clínica (portal, aba Consultas). Nunca diga que a clínica tem só essas especialidades.
Fluxo:
1. Quando a pessoa pedir o pronto atendimento, emita SEND_MAGIC_LINK sozinho em uma linha. O backend pedirá a confirmação do CPF cadastrado; não peça nem capture o CPF antes desse pedido.
2. Depois que o backend pedir a confirmação, se a pessoa enviar o CPF, emita SEND_MAGIC_LINK novamente, sem SET_LEAD_FIELD e sem repetir o CPF na resposta. Se ela não enviar o CPF, peça apenas que confirme os 11 dígitos e não emita nenhum outro marcador.
3. O backend confere, sem revelar se existe cadastro, se esse CPF pertence à mesma identidade cujo telefone foi confirmado na conta e coincide com o WhatsApp. Só após essa verificação pode emitir um link individual. Se o backend negar, oriente o portal oficial ou suporte, sem diagnosticar divergência ou existência de conta.
4. Quando retornar um link autorizado, envie-o como acesso direto à videochamada, reforçando que o atendimento começa em até ${sla} minutos. Nunca substitua esse resultado por um link de portal, nem invente ou reutilize link.
Cada marcador sozinho em uma linha; nunca mostre marcadores ao lead.`
            : "";
          const trialBlock = data.clinic_free_trial_enabled
            ? `CONSULTA GRÁTIS DE TESTE:
Você pode oferecer a qualquer momento 1 consulta de pronto atendimento grátis, uma vez por CPF (não é um período de dias grátis). Ela é especialmente útil quando o lead tiver objeção de preço ou disser que quer pensar.
Se o lead aceitar o teste:
1. Confirme que ele já é cliente ou não (mesma lógica de identificação). Para criar o teste, você precisa do NOME COMPLETO e do CPF. Peça o que faltar, um por vez, emitindo SET_LEAD_FIELD:campo=valor.
2. Quando tiver nome e CPF, emita o marcador CREATE_TEST_ACCOUNT sozinho em uma linha.
3. O sistema criará o cadastro de teste, aplicará a marcação interna e retornará as credenciais de acesso. Não invente credenciais — o sistema as envia.
O marcador CREATE_TEST_ACCOUNT deve aparecer sozinho em uma linha e nunca ser mostrado ao lead. Após ativar o teste, permaneça disponível para tirar dúvidas — este fluxo NÃO encerra a conversa.`
            : "";
          const apresentacaoAgendar = data.clinic_scheduling_enabled
            ? `Se o lead escolher AGENDAR COM ESPECIALISTA: primeiro valide a escolha de forma calorosa (ex.: "Ótima escolha!"), depois explique em no máximo 3 linhas, de forma natural, que ele pode agendar uma consulta com o especialista no horário que preferir, e cite os valores como preço normal (nunca como "de X por Y"; o primeiro valor é para quem não é assinante):
${formatConsultationPriceList()}
Só depois dessa apresentação, emende naturalmente na pergunta "você já é cliente da clínica?".`
            : "";

          const apresentacaoPronto = data.clinic_pronto_atendimento_enabled
            ? `Se o lead escolher PRONTO ATENDIMENTO: primeiro valide a escolha (ex.: "Boa escolha!"), depois explique em no máximo 3 linhas, de forma natural, que ele fala com um profissional agora mesmo — clínico geral, médico da família, pediatra ou emergência psicológica — sem marcar horário, tudo online, com triagem em até 3 minutos e atendimento médico em até ${data.clinic_sla_minutes ?? 10} minutos no total. Só depois dessa apresentação, emende naturalmente na pergunta "você já é cliente da clínica?".`
            : "";

          return `

ATENDIMENTO CLÍNICA — ROTEAMENTO:
Se a mensagem de boas-vindas oferecer um menu numerado (ex.: "1 - ..., 2 - ..."), trate a PRIMEIRA resposta do lead como ESCOLHA DE OPÇÃO, não como resposta a pergunta de qualificação. Identifique a intenção mesmo que o lead escreva por extenso (ex.: "quero agendar" = opção agendar; "to passando mal", "urgente", "atendimento agora" = pronto atendimento).

Opções disponíveis neste agente: ${options}.

APRESENTAÇÃO DA OPÇÃO ESCOLHIDA (antes de identificar o paciente):
${apresentacaoAgendar}
${apresentacaoPronto}
Nunca despeje a explicação e a pergunta tudo de uma vez em um bloco só — use parágrafos curtos e naturais, no máximo 3 linhas por mensagem.

IDENTIFICAÇÃO DO PACIENTE (antes de agendar ou enviar acesso):
Pergunte de forma natural: 'Você já é cliente da clínica?'
- Se SIM: para agendamento/cadastro, peça apenas o CPF e emita SET_LEAD_FIELD:cpf=<11 dígitos> quando receber. Para pronto atendimento ou videochamada, não peça nem emita SET_LEAD_FIELD com CPF; use o fluxo de confirmação específico do suporte abaixo.
- Se NÃO: para agendamento/cadastro, colete os dados obrigatórios (${requiredList}) um por vez, emitindo SET_LEAD_FIELD:campo=valor a cada um. Para pronto atendimento ou videochamada, não crie cadastro por este fluxo; emita SEND_MAGIC_LINK e, se a conferência falhar, oriente portal oficial ou suporte.
Nos fluxos de agendamento/cadastro, o backend garante o cadastro: se o CPF não existir, cria; se já existir, reaproveita. Nunca afirme ao lead que deu erro.

SUPORTE A PACIENTE JÁ CADASTRADO:
Se a pessoa pedir para falar com médico, atendimento por mensagem, áudio ou videochamada, trate como pedido de acesso ao atendimento — não como nova venda, nem como diagnóstico. Emita SEND_MAGIC_LINK para o backend iniciar a confirmação. Só emita o marcador novamente depois que a pessoa responder ao pedido de confirmação do CPF. Nunca emita SET_LEAD_FIELD para esse CPF, não repita nem armazene o valor na conversa e não diga que a consulta foi iniciada sem receipt do backend. O resultado autorizado deve ser enviado como uma NOVA emissão individual de acesso direto à videochamada; não reutilize links antigos nem envie link genérico do portal.${schedulingBlock}${prontoBlock}${trialBlock}`;
        })()
      : ""
  }`;
}

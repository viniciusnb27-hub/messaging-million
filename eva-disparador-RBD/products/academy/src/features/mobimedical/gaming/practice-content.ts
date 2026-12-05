import type { GamePracticeChallenge, GamePracticeMode } from "@/features/mobimedical/gaming/types";

export const practiceChallenges: readonly GamePracticeChallenge[] = [
  {
    id: "duty-question-first",
    mode: "duty",
    title: "Pergunte antes de oferecer",
    context: "Uma gestora pede o preço logo na primeira mensagem.",
    prompt: "Qual resposta abre espaço para um diagnóstico útil?",
    competency: "spin",
    choices: [
      { id: "diagnose", label: "Antes de valores, posso entender quantas vidas, turnos e qual dificuldade de acesso vocês vivem hoje?", correct: true, feedback: "Boa abertura: você acolheu o pedido e pediu contexto antes de recomendar." },
      { id: "price", label: "O combo custa R$ 49,90 por vida. Posso mandar o contrato?", correct: false, feedback: "Preço sem contexto reduz a conversa a comparação e pode levar ao produto errado." },
      { id: "presentation", label: "Vou enviar uma apresentação completa para você avaliar.", correct: false, feedback: "Material não substitui diagnóstico. Primeiro descubra o cenário." },
    ],
    explanation: "Diagnóstico reduz erro de indicação e transforma preço em consequência do valor percebido.",
  },
  {
    id: "duty-pain-fast",
    mode: "duty",
    title: "Descubra a dor em poucas interações",
    context: "Uma empresa logística opera em três turnos e relata faltas inesperadas.",
    prompt: "Qual pergunta aprofunda o problema sem criar medo?",
    competency: "spin",
    choices: [
      { id: "impact", label: "Quando uma falta acontece no turno da noite, como a operação reorganiza a equipe e que impacto isso gera?", correct: true, feedback: "Você conectou o problema ao impacto operacional real." },
      { id: "discount", label: "Se eu der desconto, vocês fecham hoje?", correct: false, feedback: "Desconto não esclarece a necessidade nem o impacto." },
      { id: "blame", label: "Por que o RH ainda não resolveu esse problema?", correct: false, feedback: "A pergunta acusa o cliente e prejudica a confiança." },
    ],
    explanation: "Perguntas de impacto devem revelar consequências reais, sem pressão ou dramatização artificial.",
  },
  {
    id: "duty-fix-promise",
    mode: "duty",
    title: "Corrija uma promessa indevida",
    context: "Um vendedor afirmou que a MobiMedical resolve toda a NR-1.",
    prompt: "Como corrigir a informação com transparência?",
    competency: "compliance",
    choices: [
      { id: "safe", label: "Preciso corrigir um ponto: apoiamos a frente psicossocial e indicadores, mas não substituímos PGR, PCMSO, laudos ou a gestão técnica de SST.", correct: true, feedback: "Correção clara, responsável e sem esconder o limite da solução." },
      { id: "hide", label: "Melhor não voltar ao assunto para não gerar insegurança.", correct: false, feedback: "O silêncio mantém a promessa indevida e aumenta o risco comercial." },
      { id: "guarantee", label: "Na prática resolve, mesmo que o contrato diga outra coisa.", correct: false, feedback: "Essa frase reforça uma promessa proibida." },
    ],
    explanation: "Confiança sustentável exige corrigir rapidamente qualquer expectativa incorreta.",
  },
  {
    id: "duty-decision-maker",
    mode: "duty",
    title: "Identifique quem decide",
    context: "O RH gostou da solução, mas a dor principal está na escala das lojas.",
    prompt: "Quem deve participar do próximo encontro?",
    competency: "qualification",
    choices: [
      { id: "operations", label: "RH e liderança de Operações, com Financeiro quando houver validação orçamentária.", correct: true, feedback: "Você reuniu quem entende a dor, a operação e a decisão econômica." },
      { id: "rh-only", label: "Somente RH, para evitar muitas pessoas na reunião.", correct: false, feedback: "O RH pode ser decisor parcial. A operação precisa validar impacto e implantação." },
      { id: "all", label: "Todos os colaboradores da empresa.", correct: false, feedback: "Uma reunião ampla não substitui a identificação dos papéis decisórios." },
    ],
    explanation: "Uma boa próxima conversa inclui quem sente o impacto e quem aprova a decisão.",
  },
  {
    id: "duty-next-step",
    mode: "duty",
    title: "Defina o próximo passo",
    context: "A conversa foi produtiva, mas ainda faltam número de vidas e prioridade de implantação.",
    prompt: "Qual encerramento cria avanço concreto?",
    competency: "next_step",
    choices: [
      { id: "meeting", label: "Podemos marcar 20 minutos com RH e Operações para confirmar vidas, turnos e escolher entre acesso 24/7, frente psicossocial ou combinação?", correct: true, feedback: "O próximo passo tem pessoas, objetivo e informação a validar." },
      { id: "wait", label: "Qualquer coisa me chama.", correct: false, feedback: "A responsabilidade fica vaga e a oportunidade tende a parar." },
      { id: "pressure", label: "Preciso da assinatura ainda hoje.", correct: false, feedback: "Pressão não resolve as lacunas de diagnóstico." },
    ],
    explanation: "Próximo passo de qualidade define participantes, objetivo e compromisso de continuidade.",
  },
  {
    id: "arena-health-plan",
    mode: "arena",
    title: "Já temos plano",
    context: "A empresa já oferece plano de saúde.",
    prompt: "Como posicionar a MobiMedical?",
    competency: "objections",
    choices: [
      { id: "complement", label: "Ótimo. A MobiMedical pode complementar o cuidado, ampliando acesso digital e preventivo. Como a equipe usa o benefício atual nos diferentes turnos?", correct: true, feedback: "Você reconheceu o benefício existente e abriu diagnóstico." },
      { id: "replace", label: "Nosso serviço substitui o plano por um custo menor.", correct: false, feedback: "A MobiMedical não deve ser apresentada como substituta do plano de saúde." },
    ],
    explanation: "A resposta segura reconhece o cenário e investiga lacunas de acesso e uso.",
  },
  {
    id: "arena-expensive",
    mode: "arena",
    title: "Está caro",
    context: "O cliente questiona o investimento após uma apresentação inicial.",
    prompt: "Qual resposta mantém a conversa consultiva?",
    competency: "objections",
    choices: [
      { id: "value", label: "Entendo. Para comparar com justiça, qual parte do investimento parece distante do impacto que vocês esperam resolver?", correct: true, feedback: "Você acolheu a objeção e voltou ao valor percebido." },
      { id: "discount", label: "Posso dar desconto agora se você fechar.", correct: false, feedback: "Desconto imediato evita entender a objeção real." },
    ],
    explanation: "Preço pode esconder dúvida de valor, prioridade ou orçamento. Descubra antes de negociar.",
  },
  {
    id: "arena-send-deck",
    mode: "arena",
    title: "Manda apresentação",
    context: "O contato pede material antes de explicar o cenário.",
    prompt: "Como enviar algo útil sem encerrar a conversa?",
    competency: "communication",
    choices: [
      { id: "tailor", label: "Envio sim. Para destacar o que importa, posso confirmar número de vidas, turnos e a principal dificuldade de acesso?", correct: true, feedback: "Você aceitou o pedido e personalizou o próximo passo." },
      { id: "generic", label: "Claro, está no nosso site. Depois você me avisa.", correct: false, feedback: "O envio genérico não cria contexto nem continuidade." },
    ],
    explanation: "Material funciona melhor quando responde a uma necessidade já identificada.",
  },
  {
    id: "arena-think",
    mode: "arena",
    title: "Vou pensar",
    context: "O cliente encerra com uma resposta vaga.",
    prompt: "Qual pergunta respeita o tempo e gera clareza?",
    competency: "next_step",
    choices: [
      { id: "clarify", label: "Perfeito. Para eu não pressionar nem deixar informação faltando: o que você precisa avaliar e quem mais participa dessa decisão?", correct: true, feedback: "Você respeitou o ritmo e esclareceu o processo decisório." },
      { id: "chase", label: "Então vou ligar todos os dias até você decidir.", correct: false, feedback: "Insistência sem acordo prejudica a relação." },
    ],
    explanation: "A objeção pode indicar falta de informação, prioridade ou alinhamento interno.",
  },
  {
    id: "arena-adoption",
    mode: "arena",
    title: "A equipe não vai usar",
    context: "O RH teme baixa adesão ao benefício.",
    prompt: "Como tratar a preocupação?",
    competency: "implementation",
    choices: [
      { id: "plan", label: "É uma preocupação válida. Como vocês comunicam benefícios hoje? Podemos desenhar implantação, suporte humano e ações de adesão para os diferentes turnos.", correct: true, feedback: "Você transformou a objeção em plano de implantação." },
      { id: "guarantee", label: "Garantimos que todos vão usar.", correct: false, feedback: "Não é possível garantir adesão ou comportamento individual." },
    ],
    explanation: "Adesão depende de comunicação, acesso, liderança e acompanhamento, não de promessa absoluta.",
  },
  {
    id: "arena-nr1",
    mode: "arena",
    title: "Isso resolve NR-1?",
    context: "A empresa procura apoio para riscos psicossociais.",
    prompt: "Qual resposta preserva o limite técnico?",
    competency: "compliance",
    choices: [
      { id: "safe", label: "A solução apoia a frente psicossocial e os indicadores, mas não substitui PGR, PCMSO, laudos ou a gestão técnica de SST.", correct: true, feedback: "Resposta precisa e segura." },
      { id: "all", label: "Sim, resolve toda a NR-1 sem precisar de consultoria técnica.", correct: false, feedback: "Essa é uma promessa proibida e cria risco regulatório." },
    ],
    explanation: "MobiMedical apoia a estratégia; obrigações técnicas continuam sob responsabilidade dos profissionais competentes.",
  },
  {
    id: "arena-certificate",
    mode: "arena",
    title: "Vocês garantem atestado?",
    context: "O cliente pergunta sobre resultado clínico.",
    prompt: "Como responder corretamente?",
    competency: "compliance",
    choices: [
      { id: "clinical", label: "Não. Atestados e prescrições dependem da avaliação e da indicação clínica do profissional de saúde.", correct: true, feedback: "Você preservou a autonomia clínica." },
      { id: "yes", label: "Sim, todo atendimento gera atestado se o colaborador pedir.", correct: false, feedback: "Atestado garantido é uma promessa clínica proibida." },
    ],
    explanation: "O vendedor explica o acesso ao cuidado, sem prometer condutas clínicas.",
  },
  {
    id: "arena-immediate",
    mode: "arena",
    title: "O atendimento é imediato?",
    context: "O cliente busca acesso rápido.",
    prompt: "Qual linguagem é segura?",
    competency: "product",
    choices: [
      { id: "access", label: "O serviço amplia o acesso 24/7. O tempo e a conduta dependem da demanda e da avaliação profissional; quando necessário, há orientação para atendimento presencial.", correct: true, feedback: "Você explicou disponibilidade sem prometer fila zero." },
      { id: "zero", label: "Sim, é sempre imediato e sem nenhuma fila.", correct: false, feedback: "Não prometa tempo absoluto de atendimento." },
    ],
    explanation: "Disponibilidade 24/7 não significa garantia absoluta de atendimento instantâneo.",
  },
  {
    id: "lab-restaurant",
    mode: "laboratory",
    title: "Restaurante em três turnos",
    context: "180 vidas, dificuldade noturna, faltas inesperadas e plano atual pouco utilizado.",
    prompt: "Qual combinação conecta dor, solução, limite e próximo passo?",
    competency: "solution_fit",
    choices: [
      { id: "fit", label: "Acesso digital 24/7 como complemento, diagnóstico de adesão, limite claro sobre NR-1 e reunião com RH + Operações.", correct: true, feedback: "A solução conversa com acesso, implantação, compliance e decisão." },
      { id: "nr1-only", label: "Prometer NR-1 completa e enviar apenas o preço por vida.", correct: false, feedback: "A proposta ignora a dor operacional e viola compliance." },
    ],
    explanation: "Solução consultiva liga contexto, impacto, produto adequado, limites e próximo passo.",
  },
  {
    id: "lab-family",
    mode: "laboratory",
    title: "Família buscando acesso",
    context: "Casal com dois filhos quer orientação rápida e pediatria, sem vínculo empresarial.",
    prompt: "Qual desenho é adequado?",
    competency: "solution_fit",
    choices: [
      { id: "b2c", label: "Plano Familiar B2C, explicando acesso, pediatria e avaliação clínica sem prometer receita ou atestado.", correct: true, feedback: "Você diferenciou consumidor final de empresa e indicou o plano coerente." },
      { id: "b2b", label: "Combo B2B NR-1 para quatro vidas.", correct: false, feedback: "NR-1 é uma necessidade empresarial; o contexto apresentado é B2C." },
    ],
    explanation: "B2C atende consumidor final e família; B2B atende empresas e suas operações.",
  },
  {
    id: "lab-logistics",
    mode: "laboratory",
    title: "Logística com bases distribuídas",
    context: "Empresa com 320 vidas, várias bases, absenteísmo e preocupação com riscos psicossociais.",
    prompt: "Qual proposta inicial é mais responsável?",
    competency: "qualification",
    choices: [
      { id: "diagnose", label: "Mapear bases, turnos, acesso atual, impacto e responsáveis por SST antes de simular combo B2B e implantação por etapas.", correct: true, feedback: "Você preservou diagnóstico, escala e responsabilidades técnicas." },
      { id: "guarantee", label: "Garantir redução de afastamentos e substituir toda a gestão de SST.", correct: false, feedback: "Não se garante resultado clínico nem se substitui gestão técnica de SST." },
    ],
    explanation: "Contas maiores exigem diagnóstico de implantação, adesão, decisores e compliance.",
  },
] as const;

export function getPracticeChallenges(mode: GamePracticeMode) {
  return practiceChallenges.filter((challenge) => challenge.mode === mode);
}

export function getPracticeChallenge(challengeId: string) {
  return practiceChallenges.find((challenge) => challenge.id === challengeId) ?? null;
}

export const practiceChallengeTotals: Record<GamePracticeMode, number> = {
  duty: getPracticeChallenges("duty").length,
  arena: getPracticeChallenges("arena").length,
  laboratory: getPracticeChallenges("laboratory").length,
};

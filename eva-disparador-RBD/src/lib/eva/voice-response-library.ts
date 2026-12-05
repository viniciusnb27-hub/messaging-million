export type VoiceResponseLibrarySeed = {
  intentCode: string;
  question: string;
  answer: string;
  category: "Produto" | "Planos" | "Atendimento" | "Empresas" | "Segurança";
};

/**
 * Conteúdo comercial canônico da MobiMedical. Esta lista é um artefato de
 * produto, nunca deriva de conversas ou dados de clientes. O banco usa os
 * mesmos `intentCode` para ligar texto, áudio e auditoria de versão.
 */
export const MOBIMEDICAL_VOICE_RESPONSE_LIBRARY: readonly VoiceResponseLibrarySeed[] = [
  {
    intentCode: "mobimedical_overview",
    category: "Produto",
    question: "O que é a MobiMedical?",
    answer:
      "A MobiMedical é uma policlínica médica digital. Pelo celular, você recebe orientação profissional por videoconferência, sempre respeitando os limites da telemedicina.",
  },
  {
    intentCode: "individual_plan_price",
    category: "Planos",
    question: "Quanto custa o plano individual?",
    answer:
      "O plano individual parte de trinta e nove reais e noventa centavos por mês, conforme a oferta vigente. Quer que eu apresente as opções disponíveis para você?",
  },
  {
    intentCode: "family_dual_plans",
    category: "Planos",
    question: "Existe plano para duas pessoas ou família?",
    answer:
      "Sim. Há opção para duas pessoas e plano familiar para o titular e até dois dependentes, conforme a oferta vigente. Eu posso mostrar o formato mais adequado para sua família.",
  },
  {
    intentCode: "psychology_coverage_price",
    category: "Atendimento",
    question: "Psicologia está incluída e funciona 24 horas?",
    answer:
      "Psicologia depende de agenda e não é um atendimento vinte e quatro horas. Para assinantes elegíveis, a consulta custa quarenta e nove reais e noventa centavos.",
  },
  {
    intentCode: "digital_medical_care_247",
    category: "Atendimento",
    question: "Há atendimento médico 24 horas?",
    answer:
      "O pronto atendimento médico digital funciona vinte e quatro horas por dia, todos os dias. Outras especialidades seguem disponibilidade e agenda.",
  },
  {
    intentCode: "trial_pa_eligibility",
    category: "Produto",
    question: "Como funciona o teste?",
    answer:
      "Você pode conhecer a experiência com sete dias de teste e uma consulta gratuita elegível de pronto atendimento. Depois do período, é necessário contratar um plano para continuar.",
  },
  {
    intentCode: "b2b_nr1_offer",
    category: "Empresas",
    question: "Vocês atendem empresas com NR-1?",
    answer:
      "Sim, temos soluções para empresas com telemedicina e apoio relacionado à NR-1. A proposta é consultiva e depende do número de vidas e da oferta vigente.",
  },
  {
    intentCode: "b2b_qualification",
    category: "Empresas",
    question: "Como contratar para minha empresa?",
    answer:
      "Para empresas, eu entendo primeiro o número de vidas, a região e a necessidade principal. Assim, a equipe apresenta a opção adequada sem prometer condições fora da oferta vigente.",
  },
  {
    intentCode: "partnership_white_label",
    category: "Empresas",
    question: "Vocês fazem white label ou parcerias?",
    answer:
      "A MobiMedical não oferece white label. Podemos avaliar parceria, indicação, co-marketing, integração ou projeto conjunto com papéis claros.",
  },
  {
    intentCode: "commercial_privacy_and_access",
    category: "Segurança",
    question: "Posso enviar sintomas ou CPF por aqui?",
    answer:
      "Para sua privacidade, não envie detalhes clínicos neste chat comercial. Para cadastro e acesso, eu direciono você ao fluxo seguro no momento certo.",
  },
];

// Biblioteca inicial de peças, segmentos e leads fictícios da Eva (mensagens variadas).
// Tudo aqui é texto escrito à mão (sem IA no envio). O compositor (mensagensVariadas.ts)
// monta as mensagens; a identificação (Eva, da MobiMedical) e o SAIR são postos pelo código,
// por isso NÃO aparecem nas peças de abertura.
//
// Regras seguidas: 1ª mensagem não vende (gancho = afirmação curta, pergunta fácil); sem link,
// preço, "grátis", promoção ou promessa; MEI fala de "você e sua família"; B2B fala de "você e
// seus colaboradores" (NR-1 só nos benefícios) e nunca de família/dependentes.

import {
  derivarFatos,
  type FatoChave,
  type LeadInput,
  type Peca,
  type SegmentoDef,
} from "./mensagensVariadas.ts";

// ── Segmentos ────────────────────────────────────────────────────────────────────────────

const H_PADRAO = [
  { inicio: "09:00", fim: "12:00" },
  { inicio: "14:00", fim: "18:00" },
];

// Restaurantes: o horário de chuva (adiado para o fim da tarde) é regra do disparo, não do tipo.
export const SEGMENTOS_INICIAIS: SegmentoDef[] = [
  {
    slug: "mei_beleza",
    nome: "Beleza e estética",
    audiencia: "mei",
    cnaes: ["9602"],
    ordem: 10,
    horarios: [
      { inicio: "08:00", fim: "10:00" },
      { inicio: "14:00", fim: "16:00" },
    ],
  },
  {
    slug: "mei_vendedor",
    nome: "Vendedor e revendedor autônomo",
    audiencia: "mei",
    cnaes: ["7319", "4789"],
    ordem: 20,
    horarios: H_PADRAO,
  },
  {
    slug: "mei_entregador",
    nome: "Entregador, motoboy, motorista e frete",
    audiencia: "mei",
    cnaes: ["5320", "4930", "4923", "5229"],
    ordem: 30,
    horarios: [
      { inicio: "09:30", fim: "11:30" },
      { inicio: "14:00", fim: "16:30" },
    ],
  },
  {
    slug: "mei_restaurantes",
    nome: "Restaurantes, lanchonetes e marmitas (iFood)",
    audiencia: "mei",
    cnaes: ["5611", "5612", "5620"],
    ordem: 40,
    horarios: [{ inicio: "14:00", fim: "17:00" }],
  },
  {
    slug: "mei_vestuario",
    nome: "Vestuário e varejo",
    audiencia: "mei",
    cnaes: ["4781", "47"],
    ordem: 50,
    horarios: H_PADRAO,
  },
  {
    slug: "mei_ensino",
    nome: "Ensino livre, aulas e personal",
    audiencia: "mei",
    cnaes: ["8599", "8593", "9313"],
    ordem: 60,
    horarios: H_PADRAO,
  },
  {
    slug: "mei_obras",
    nome: "Obras e reformas",
    audiencia: "mei",
    cnaes: ["4399", "433", "4321", "4322"],
    ordem: 70,
    horarios: H_PADRAO,
  },
  {
    slug: "mei_generico",
    nome: "Demais MEI de alta afinidade",
    audiencia: "mei",
    cnaes: [],
    ordem: 80,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_saloes",
    nome: "Salões com ajudantes",
    audiencia: "b2b",
    cnaes: ["9602"],
    ordem: 110,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_alimentacao",
    nome: "Restaurantes e padarias",
    audiencia: "b2b",
    cnaes: ["5611", "5612", "5620", "1091"],
    ordem: 120,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_mercadinhos",
    nome: "Mercadinhos e varejo",
    audiencia: "b2b",
    cnaes: ["4711", "4712", "47"],
    ordem: 130,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_transporte",
    nome: "Transporte e frete",
    audiencia: "b2b",
    cnaes: ["4930", "4923", "5229"],
    ordem: 140,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_construcao",
    nome: "Construção",
    audiencia: "b2b",
    cnaes: ["4399", "433", "4120", "4321", "4322"],
    ordem: 150,
    horarios: H_PADRAO,
  },
  {
    slug: "b2b_generico",
    nome: "Demais empresas de alta afinidade",
    audiencia: "b2b",
    cnaes: [],
    ordem: 160,
    horarios: H_PADRAO,
  },
];

// ── Peças ────────────────────────────────────────────────────────────────────────────────

export type PecaSeed = Omit<Peca, "id"> & { produto: "mobimedical" };

/** Id estável: segmento.etapa.parte.indice (o índice é a posição dentro do mesmo grupo). */
export function idDaPeca(seed: PecaSeed, indice: number): string {
  return `${seed.segmento}.${seed.etapa}.${seed.parte}.${indice}`;
}

type EtapaSeed = "abertura" | "pos_resposta" | "followup";
type ParteSeed = "saudacao" | "gancho" | "pergunta" | "beneficio";

const PECAS: PecaSeed[] = [];

function add(
  segmento: string,
  etapa: EtapaSeed,
  parte: ParteSeed,
  textos: string[],
  extras: FatoChave[] = [],
  followupAposHoras?: 24 | 72,
): void {
  for (const texto of textos) {
    PECAS.push({
      produto: "mobimedical",
      segmento,
      etapa,
      parte,
      texto,
      fatos: derivarFatos(texto, extras),
      ...(etapa === "followup" ? { followupAposHoras } : {}),
    });
  }
}

const gancho = (s: string, t: string[], e: FatoChave[] = []) => add(s, "abertura", "gancho", t, e);
const perg = (s: string, t: string[]) => add(s, "abertura", "pergunta", t);
const bene = (s: string, t: string[]) => add(s, "pos_resposta", "beneficio", t);
const pperg = (s: string, t: string[]) => add(s, "pos_resposta", "pergunta", t);
const fup = (s: string, horas: 24 | 72, parte: ParteSeed, textos: string[]) =>
  add(s, "followup", parte, textos, [], horas);

// ── MEI: restaurantes (canal iFood) ─────────────────────────────────────────────────────

gancho("mei_restaurantes", [
  "Vi que {negocio} está no iFood.",
  "Você toca {negocio} e atende pelo iFood.",
  "Quem trabalha com {atividade} quase não para na hora do almoço.",
  "Cozinhar e dar conta dos pedidos do iFood ao mesmo tempo dá trabalho.",
  "Dá para ver que o iFood faz parte da sua rotina.",
  "Tocar {negocio} é um trabalho que começa cedo.",
  "Cozinhar, embalar e despachar pedido é uma rotina puxada.",
  "Trabalhar com {atividade} pede muita disposição.",
  "Vi {negocio} {bairro_ou_cidade}, no iFood.",
  "Você toca {negocio} {bairro_ou_cidade}.",
]);
perg("mei_restaurantes", [
  "Você ainda trabalha com o iFood?",
  "A maior parte dos seus pedidos vem pelo iFood?",
  "Tem alguém te ajudando na cozinha?",
  "O movimento maior é no almoço ou no jantar?",
  "Posso te perguntar uma coisa rápida sobre a sua cozinha?",
  "Você é quem cuida dos pedidos por aí?",
  "Você atende mais pelo iFood ou direto com o cliente?",
  "A cozinha segue funcionando normalmente por aí?",
  "Dá para falar um instante com quem cuida do cardápio?",
]);
bene("mei_restaurantes", [
  "A MobiMedical é telemedicina: consulta com médico por vídeo, pelo celular, sem sair de casa.",
  "Dá para falar com um médico sem fila e sem largar a cozinha por horas.",
  "A consulta é por vídeo, pelo celular, e vale para você e sua família.",
  "Quem trabalha em cozinha raramente tem tempo de ir ao posto; aqui o médico vem pela tela.",
  "É atendimento médico por vídeo, de onde você estiver, sem pegar fila.",
  "Para quem passa o dia entre o fogão e os pedidos, ter médico no celular ajuda bastante.",
  "Funciona assim: você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é cuidar da saúde de quem vive na correria da cozinha, junto com a família.",
  "Você consulta no intervalo entre um pedido e outro, sem sair de casa.",
]);
pperg("mei_restaurantes", [
  "Quer que eu te explique como funciona?",
  "Posso te contar em poucas linhas como é?",
  "Faz sentido para a sua rotina de cozinha?",
  "Você já usou telemedicina alguma vez?",
  "Quer entender como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Tem interesse em saber mais?",
  "Hoje, quando precisa de médico, como você faz?",
]);

// ── MEI: beleza e estética ──────────────────────────────────────────────────────────────

gancho("mei_beleza", [
  "Você cuida de {negocio} e da imagem de muita gente.",
  "Trabalhar com {atividade} é ficar horas em pé, atendendo.",
  "Você tem muito capricho com {negocio}.",
  "Agenda cheia quase não deixa tempo para a própria saúde.",
  "Quem cuida da beleza dos outros costuma deixar a própria saúde para depois.",
  "Você toca {negocio} {bairro_ou_cidade}.",
  "Quem trabalha com {atividade} {bairro_ou_cidade} conhece bem uma agenda lotada.",
  "Atender o dia inteiro é um trabalho que cansa.",
  "Vi que você trabalha com {atividade}.",
  "Em espaço pequeno, tudo passa por você.",
]);
perg("mei_beleza", [
  "Você ainda atende com horário marcado?",
  "Seu movimento é maior de manhã ou à tarde?",
  "Tem alguém te ajudando por aí?",
  "Posso te fazer uma pergunta rápida sobre o seu trabalho?",
  "Você é quem cuida da agenda por aí?",
  "Você atende em espaço próprio?",
  "Dá para falar um instante com quem cuida do espaço?",
  "Você segue atendendo por aí?",
  "A agenda costuma lotar no fim de semana?",
]);
bene("mei_beleza", [
  "A MobiMedical é telemedicina: você conversa com um médico por vídeo, pelo celular, sem sair de casa.",
  "Para quem passa o dia atendendo, consultar pelo celular evita perder meio dia na fila.",
  "A consulta é por vídeo e pode ser para você e sua família, sem deslocamento.",
  "É atendimento médico por vídeo, para encaixar entre um atendimento e outro.",
  "Em vez de fechar a agenda para ir ao médico, você consulta pelo celular.",
  "Funciona sem fila: você abre o atendimento no celular e fala com o médico por vídeo.",
  "A ideia é que você e sua família tenham médico à mão, sem sair de casa.",
  "Muita gente da beleza deixa a saúde para depois por falta de tempo; a consulta por vídeo ajuda nisso.",
  "Você fala com o médico de onde estiver, inclusive do próprio espaço de trabalho.",
]);
pperg("mei_beleza", [
  "Quer que eu explique como funciona?",
  "Posso te contar rapidinho como é?",
  "Isso ajudaria na sua rotina de agenda?",
  "Você já usou consulta por vídeo antes?",
  "Quer saber como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Faz sentido para você?",
  "Você teria interesse em conhecer?",
]);

// ── MEI: vendedor e revendedor autônomo ─────────────────────────────────────────────────

gancho("mei_vendedor", [
  "Quem trabalha com {atividade} vive no celular, atendendo cliente.",
  "Vender por conta própria é um trabalho de muita estrada e muita conversa.",
  "Você trabalha por conta própria, com {atividade}.",
  "Quem vende por conta própria só ganha quando está na rua ou no WhatsApp.",
  "Dá para ver que você leva {negocio} a sério.",
  "Vi que você trabalha com {atividade} {bairro_ou_cidade}.",
  "Autônomo não tem quem cubra quando precisa faltar um dia.",
  "Quem vive de {atividade} sabe como cada dia parado pesa.",
  "Revender e atender cliente ao mesmo tempo toma o dia todo.",
  "Você tem {negocio} e horário de cliente para cumprir.",
]);
perg("mei_vendedor", [
  "Você vende mais pelo WhatsApp ou pessoalmente?",
  "Você trabalha por conta própria há bastante tempo?",
  "Posso te fazer uma pergunta rápida sobre as suas vendas?",
  "Você é quem toca tudo por aí?",
  "Dá para falar um instante com quem cuida das vendas?",
  "Você vende de porta em porta ou por catálogo?",
  "Seu movimento maior é no começo ou no fim do mês?",
  "Você segue trabalhando com vendas?",
  "Tem alguém te ajudando nas vendas?",
]);
bene("mei_vendedor", [
  "A MobiMedical é telemedicina: você fala com um médico por vídeo, pelo celular, sem sair de casa.",
  "Quem vive de vender não pode perder o dia na fila; a consulta é por vídeo, de onde você estiver.",
  "O atendimento é pelo celular, e vale para você e sua família.",
  "Entre uma visita e outra, dá para consultar por vídeo, sem pegar fila.",
  "Para autônomo, cada dia parado conta; por isso a consulta é rápida e sem deslocamento.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é que você e sua família tenham médico a um toque, sem sair de casa.",
  "Funciona no WhatsApp e por vídeo, na rua ou em casa.",
  "Quem trabalha por conta própria nem sempre tem plano de saúde; aqui o médico atende pelo celular.",
]);
pperg("mei_vendedor", [
  "Quer que eu te explique como funciona?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje você tem algum atendimento médico fácil de usar?",
  "Faz sentido para o seu dia a dia?",
  "Quer ver como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Tem interesse em conhecer?",
  "Você já fez consulta por vídeo alguma vez?",
]);

// ── MEI: entregador, motoboy, motorista e frete ─────────────────────────────────────────

gancho("mei_entregador", [
  "Trabalhar com {atividade} é passar o dia na rua.",
  "Quem faz entrega sabe que parar para ir ao médico custa um dia de trabalho.",
  "Você trabalha com {atividade}, e isso pede muita disposição.",
  "Motoboy, motorista ou frete: quem trabalha na rua não costuma ter plano de saúde.",
  "Vi que você trabalha com {atividade} {bairro_ou_cidade}.",
  "Quem vive do volante ou da moto sente cada hora parada.",
  "Rodar o dia todo cansa, e a saúde acaba ficando para depois.",
  "Dá para ver que você leva {negocio} a sério.",
  "No trânsito {bairro_ou_cidade}, cada corrida conta.",
  "Trabalhar por conta própria na rua é um serviço pesado.",
]);
perg("mei_entregador", [
  "Você trabalha com moto, carro ou caminhão?",
  "Você roda mais de manhã ou à tarde?",
  "Você trabalha por aplicativo ou por conta própria?",
  "Posso te fazer uma pergunta rápida sobre o seu trabalho?",
  "Você ainda está rodando por aí?",
  "Dá para falar um instante com você?",
  "Você faz mais entrega ou frete?",
  "Você trabalha sozinho no dia a dia?",
  "Seu movimento maior é na semana ou no fim de semana?",
]);
bene("mei_entregador", [
  "A MobiMedical é telemedicina: consulta com médico por vídeo, pelo celular, sem sair de casa.",
  "Você consulta no intervalo entre uma corrida e outra, sem pegar fila e sem perder o dia.",
  "O atendimento é pelo celular e vale para você e sua família.",
  "Quem vive na rua não tem hora para ir ao posto; aqui a consulta é por vídeo, de onde você estiver.",
  "Para quem trabalha horas no trânsito e chega cansado, falar com médico pelo celular ajuda bastante.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é cuidar da sua saúde sem tirar você do trabalho por horas.",
  "Funciona pelo WhatsApp e por vídeo, também para a sua família.",
  "Muita gente da estrada não tem plano; a consulta por vídeo foi pensada para essa rotina.",
]);
pperg("mei_entregador", [
  "Quer que eu te explique como funciona?",
  "Posso te contar em poucas linhas?",
  "Isso ajudaria na sua rotina de rua?",
  "Você tem algum plano de saúde hoje?",
  "Quer ver como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Faz sentido para o seu trabalho?",
  "Você já fez consulta por vídeo?",
]);

// ── MEI: vestuário e varejo ─────────────────────────────────────────────────────────────

gancho("mei_vestuario", [
  "Quem trabalha com {atividade} passa o dia atendendo e arrumando a loja.",
  "Você toca {negocio} {bairro_ou_cidade}.",
  "Loja pequena depende muito de quem está no balcão.",
  "Vi que você trabalha com {atividade}.",
  "Quem tem loja sabe que fechar as portas para ir ao médico custa venda.",
  "Cuidar de {negocio} sozinho ou com pouca gente toma o dia todo.",
  "Estoque, vitrine e atendimento: o varejo pequeno nunca para.",
  "Trabalhar com {atividade} {bairro_ou_cidade} exige estar sempre presente.",
  "Dá para ver que você tem capricho com {negocio}.",
  "No comércio, o dia só rende com a porta aberta.",
]);
perg("mei_vestuario", [
  "Você tem loja física ou vende de outro jeito?",
  "Seu movimento maior é na semana ou no fim de semana?",
  "Você atende sozinho ou tem ajudante?",
  "Posso te fazer uma pergunta rápida sobre o seu comércio?",
  "Você é quem cuida da loja por aí?",
  "Dá para falar um instante com quem cuida do negócio?",
  "Você também vende pelo WhatsApp ou pelo Instagram?",
  "O negócio segue funcionando normalmente?",
  "Você trabalha com revenda ou com produção própria?",
]);
bene("mei_vestuario", [
  "A MobiMedical é telemedicina: você consulta um médico por vídeo, pelo celular, sem sair de casa.",
  "Sem precisar fechar a loja: a consulta é por vídeo, de onde você estiver.",
  "A consulta vale para você e sua família, sem fila e sem deslocamento.",
  "Entre um atendimento e outro no balcão, dá para falar com o médico pelo celular.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é que quem toca comércio não precise escolher entre a loja e a consulta.",
  "Funciona pelo WhatsApp e por vídeo, para você e para quem mora com você.",
  "Para dono de loja pequena, o tempo é curto; por isso a consulta é rápida e sem filas.",
  "Você cuida da saúde sem perder meio dia de vendas.",
]);
pperg("mei_vestuario", [
  "Quer que eu te explique como funciona?",
  "Posso te contar o resumo em poucas linhas?",
  "Faz sentido para a rotina da sua loja?",
  "Você já usou telemedicina antes?",
  "Quer ver como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Tem interesse em conhecer?",
  "Hoje, quando precisa de médico, como você faz?",
]);

// ── MEI: ensino livre, aulas e personal ─────────────────────────────────────────────────

gancho("mei_ensino", [
  "Quem trabalha com {atividade} vive entre um aluno e outro.",
  "Dar aula o dia inteiro cansa mais do que parece.",
  "Você trabalha com {atividade}, e isso depende muito da sua voz e da sua energia.",
  "Professor e personal só trabalham bem quando estão bem de saúde.",
  "Vi que você trabalha com {atividade} {bairro_ou_cidade}.",
  "Quem dá aula por conta própria sabe que faltar um dia custa aluno.",
  "Dá para ver que você leva {negocio} a sério.",
  "Montar horário, preparar aula e atender aluno é um trabalho de bastidor.",
  "Cada aula tem hora marcada, e a sua agenda precisa ser cumprida.",
  "Trabalhar com {atividade} é cuidar dos outros e deixar a própria saúde para depois.",
]);
perg("mei_ensino", [
  "Você dá aula presencial ou on-line?",
  "Suas aulas são em grupo ou individuais?",
  "Posso te fazer uma pergunta rápida sobre o seu trabalho?",
  "Você é quem monta a sua agenda de aulas?",
  "Dá para falar um instante com você?",
  "Seus horários mais cheios são de manhã ou à noite?",
  "Você segue dando aulas por aí?",
  "Você tem muitos alunos hoje?",
  "Você trabalha sozinho ou com mais gente?",
]);
bene("mei_ensino", [
  "A MobiMedical é telemedicina: consulta com médico por vídeo, pelo celular, sem sair de casa.",
  "Entre uma aula e outra, dá para falar com o médico por vídeo, sem pegar fila.",
  "O atendimento vale para você e sua família, de onde vocês estiverem.",
  "Quem vive de dar aula não pode ficar sem voz nem sem agenda; a consulta por vídeo evita deslocamento.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é cuidar da sua saúde sem cancelar aula para ir ao posto.",
  "Funciona pelo WhatsApp e por vídeo, no horário em que você puder.",
  "Para quem trabalha por conta própria, é um jeito simples de ter médico à mão.",
  "Você fala com o médico sem sair de casa e sem desmarcar aluno.",
]);
pperg("mei_ensino", [
  "Quer que eu te explique como funciona?",
  "Posso te contar em poucas linhas como é?",
  "Isso ajudaria na sua agenda de aulas?",
  "Você já fez consulta por vídeo?",
  "Quer saber como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Faz sentido para você?",
  "Tem interesse em conhecer?",
]);

// ── MEI: obras e reformas ───────────────────────────────────────────────────────────────

gancho("mei_obras", [
  "Quem trabalha com {atividade} usa o corpo todo, todo dia.",
  "Obra e reforma exigem força, e a saúde acaba ficando para depois.",
  "Você trabalha com {atividade}, e dia parado é dia sem renda.",
  "Vi que você trabalha com {atividade} {bairro_ou_cidade}.",
  "Pedreiro, eletricista ou pintor: quem trabalha por conta própria não tem quem cubra.",
  "Dá para ver que você leva {negocio} a sério.",
  "Quem trabalha em obra sabe que um dia de fila no posto custa um dia de serviço.",
  "Trabalhar com {atividade} {bairro_ou_cidade} é muita correria entre uma obra e outra.",
  "Em reforma, o prazo do cliente não espera.",
  "Cuidar de obra e de orçamento ao mesmo tempo toma o dia inteiro.",
]);
perg("mei_obras", [
  "Você faz mais obra ou reforma?",
  "Você trabalha sozinho ou com ajudante?",
  "Posso te fazer uma pergunta rápida sobre o seu trabalho?",
  "Você ainda está pegando serviço por aí?",
  "Dá para falar um instante com você?",
  "Você atende mais casa ou empresa?",
  "Você tem serviço marcado para esta semana?",
  "Você trabalha com equipe ou por conta própria?",
  "Você pega serviço por indicação?",
]);
bene("mei_obras", [
  "A MobiMedical é telemedicina: consulta com médico por vídeo, pelo celular, sem sair de casa.",
  "Sem perder o dia de serviço na fila: você consulta por vídeo, de onde estiver.",
  "O atendimento vale para você e sua família, e é pelo celular.",
  "No fim do dia, ainda na obra ou em casa, dá para falar com o médico por vídeo.",
  "Para quem trabalha por conta própria, é um jeito simples de ter médico sem sair do serviço.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo.",
  "A ideia é cuidar da saúde de quem usa o corpo no trabalho, sem custar um dia de obra.",
  "Funciona pelo WhatsApp e por vídeo, também para quem mora com você.",
  "Dor nas costas, gripe, dúvida de exame: o médico escuta você por vídeo, sem fila.",
]);
pperg("mei_obras", [
  "Quer que eu te explique como funciona?",
  "Posso te contar em poucas linhas?",
  "Isso ajudaria na sua rotina de obra?",
  "Você tem algum plano de saúde hoje?",
  "Quer ver como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Faz sentido para o seu trabalho?",
  "Você já fez consulta por vídeo?",
]);

// ── B2B: salões com ajudantes ───────────────────────────────────────────────────────────

gancho("b2b_saloes", [
  "Salão com equipe depende de todo mundo estar bem para abrir.",
  "Você cuida de {negocio} e também de quem trabalha com você.",
  "Trabalhar com {atividade} em equipe pede uma agenda bem organizada.",
  "Vi {negocio} {bairro_ou_cidade}.",
  "Quando alguém da equipe falta, a agenda do salão inteiro sente.",
  "Salão movimentado depende de profissionais em pé o dia todo.",
  "Você cuida de {negocio} e dos horários de cada profissional.",
  "{fantasia} aparece entre os salões da região.",
  "Atender bem começa por uma equipe que está bem.",
  "Quem trabalha com {atividade} {bairro_ou_cidade} sabe como é puxado manter equipe.",
]);
perg("b2b_saloes", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Você é quem administra o salão?",
  "Posso te fazer uma pergunta rápida sobre a equipe?",
  "Quem cuida da parte de pessoal por aí?",
  "A equipe do salão é grande?",
  "Dá para falar um instante com o responsável pelo salão?",
  "Você segue à frente do salão?",
  "O salão tem quantos profissionais hoje?",
]);
bene("b2b_saloes", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, sem sair do salão.",
  "Para a equipe, é consulta por vídeo, sem fila e sem deixar a cadeira vazia por horas.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 colocou no radar das empresas.",
  "Quando alguém da equipe passa mal, a consulta por vídeo evita perder o dia inteiro.",
  "Os colaboradores usam pelo celular, de onde estiverem, sem pegar fila.",
  "Cuidar da equipe ajuda a agenda do salão a seguir de pé.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem complicar a rotina do salão.",
]);
pperg("b2b_saloes", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje a equipe tem algum atendimento de saúde?",
  "Faz sentido para o salão?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
]);

// ── B2B: restaurantes e padarias ────────────────────────────────────────────────────────

gancho("b2b_alimentacao", [
  "Cozinha, salão e entrega: quem trabalha com {atividade} tem equipe sempre em movimento.",
  "Você toca {negocio} com uma equipe que não para no horário do almoço.",
  "Cozinha quente e chão molhado pedem uma equipe bem cuidada.",
  "Vi {negocio} {bairro_ou_cidade}.",
  "{fantasia} aparece entre os lugares onde a região come.",
  "Em {negocio}, cada pessoa da equipe tem uma função que não pode faltar.",
  "Quem trabalha com {atividade} {bairro_ou_cidade} sabe como o turno é longo.",
  "Quando alguém da cozinha falta, o dia inteiro muda.",
  "Equipe de cozinha e de salão trabalha em pé, e isso cansa.",
  "Dá para ver que você leva {negocio} a sério.",
]);
perg("b2b_alimentacao", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Você é quem administra o estabelecimento?",
  "Posso te fazer uma pergunta rápida sobre a equipe?",
  "Quem cuida da parte de pessoal por aí?",
  "A equipe da cozinha e do salão é grande?",
  "Dá para falar um instante com o responsável?",
  "Você segue à frente do negócio?",
  "O movimento maior é no almoço ou no jantar?",
]);
bene("b2b_alimentacao", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, sem sair de casa.",
  "Para a equipe da cozinha e do salão, a consulta é por vídeo, sem fila e sem faltar o dia todo.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 colocou na pauta das empresas.",
  "Quando alguém da equipe adoece, a consulta por vídeo evita perder o turno inteiro.",
  "Os colaboradores usam pelo celular, de onde estiverem, sem pegar fila.",
  "Cuidar de quem trabalha em pé o dia todo ajuda o serviço a seguir normal.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem mudar a rotina da cozinha.",
]);
pperg("b2b_alimentacao", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje a equipe tem algum atendimento de saúde?",
  "Faz sentido para o seu estabelecimento?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
]);

// ── B2B: mercadinhos e varejo ───────────────────────────────────────────────────────────

gancho("b2b_mercadinhos", [
  "Caixa, reposição e atendimento: no varejo pequeno todo mundo faz de tudo.",
  "Você toca {negocio} com uma equipe que está sempre em movimento.",
  "Vi {negocio} {bairro_ou_cidade}.",
  "{fantasia} aparece entre os comércios do bairro e da região.",
  "Quem trabalha com {atividade} sabe que a loja só funciona com a equipe completa.",
  "Equipe de varejo passa o dia em pé, atendendo e repondo.",
  "Quando alguém falta, o caixa ou a reposição ficam parados.",
  "Dá para ver que você leva {negocio} a sério.",
  "Comércio de bairro vive de atendimento, e atendimento vem da equipe.",
  "Quem trabalha com {atividade} {bairro_ou_cidade} conhece a rotina de abrir cedo e fechar tarde.",
]);
perg("b2b_mercadinhos", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Você é quem administra o comércio?",
  "Posso te fazer uma pergunta rápida sobre a equipe?",
  "Quem cuida da parte de pessoal por aí?",
  "A equipe da loja é grande?",
  "Dá para falar um instante com o responsável?",
  "Você segue à frente do negócio?",
  "Quantos colaboradores têm no caixa e na reposição?",
]);
bene("b2b_mercadinhos", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, sem sair de casa.",
  "Para quem trabalha no caixa e na reposição, a consulta é por vídeo e sem fila.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 trouxe para dentro das empresas.",
  "Quando alguém da equipe precisa de médico, não precisa deixar o balcão por horas.",
  "Os colaboradores usam pelo celular, de onde estiverem, sem pegar fila.",
  "Cuidar da equipe ajuda a loja a abrir com todo mundo no lugar.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem mexer na escala da loja.",
]);
pperg("b2b_mercadinhos", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje a equipe tem algum atendimento de saúde?",
  "Faz sentido para a sua loja?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
]);

// ── B2B: transporte e frete ─────────────────────────────────────────────────────────────

gancho("b2b_transporte", [
  "Quem trabalha com {atividade} depende de motorista bem de saúde.",
  "Você cuida de {negocio} e de quem dirige para você.",
  "Motorista parado por doença é caminhão parado.",
  "Vi {negocio} {bairro_ou_cidade}.",
  "{fantasia} aparece entre as empresas de transporte da região.",
  "Quem dirige por horas sente na saúde, e a empresa sente na entrega.",
  "Trabalhar com {atividade} {bairro_ou_cidade} é lidar com prazo e com gente.",
  "Em transporte, a equipe passa mais tempo na estrada do que em casa.",
  "Cuidar de frota é também cuidar de quem está ao volante.",
  "Dá para ver que você leva {negocio} a sério.",
]);
perg("b2b_transporte", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Você é quem administra a empresa?",
  "Posso te fazer uma pergunta rápida sobre os motoristas?",
  "Quem cuida da parte de pessoal por aí?",
  "A equipe de motoristas é grande?",
  "Dá para falar um instante com o responsável?",
  "Você segue à frente do negócio?",
  "Quantos motoristas rodam com você hoje?",
]);
bene("b2b_transporte", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, de onde estiverem.",
  "Para quem vive na estrada, a consulta por vídeo evita parar o veículo para ir ao posto.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 passou a colocar na pauta das empresas.",
  "Quando um motorista precisa de médico, ele consulta pelo celular, sem fila.",
  "Os colaboradores usam pelo celular, em casa ou no intervalo da viagem.",
  "Cuidar de quem dirige ajuda a rota a seguir no prazo.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem tirar o veículo da operação.",
]);
pperg("b2b_transporte", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje os motoristas têm algum atendimento de saúde?",
  "Faz sentido para a sua operação?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
]);

// ── B2B: construção ─────────────────────────────────────────────────────────────────────

gancho("b2b_construcao", [
  "Obra depende de gente em pé, com o corpo todo no trabalho.",
  "Você cuida de {negocio} e de quem está no canteiro.",
  "Quem trabalha com {atividade} sabe que obra parada atrasa tudo.",
  "Vi {negocio} {bairro_ou_cidade}.",
  "{fantasia} aparece entre as construtoras e empreiteiras da região.",
  "Equipe de obra tem prazo, e o prazo não espera ninguém adoecer.",
  "Trabalhar com {atividade} {bairro_ou_cidade} é lidar com cronograma e equipe.",
  "Em obra, segurança e saúde andam juntas.",
  "Cuidar da equipe de campo é parte de tocar uma obra bem feita.",
  "Dá para ver que você leva {negocio} a sério.",
]);
perg("b2b_construcao", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Você é quem administra a empresa?",
  "Posso te fazer uma pergunta rápida sobre a equipe de obra?",
  "Quem cuida da parte de pessoal por aí?",
  "A equipe de campo é grande?",
  "Dá para falar um instante com o responsável?",
  "Você segue à frente das obras?",
  "Quantas pessoas estão em obra com você neste momento?",
]);
bene("b2b_construcao", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, sem sair de casa.",
  "Para a equipe de obra, a consulta é por vídeo e sem fila, sem tirar o pessoal do canteiro por horas.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 trouxe para a rotina das empresas.",
  "Quando alguém da equipe precisa de médico, consulta pelo celular, no fim do expediente.",
  "Os colaboradores usam pelo celular, de onde estiverem, sem pegar fila.",
  "Cuidar de quem trabalha com o corpo ajuda a obra a cumprir o cronograma.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem mexer no cronograma da obra.",
]);
pperg("b2b_construcao", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje a equipe de obra tem algum atendimento de saúde?",
  "Faz sentido para a sua empresa?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
]);

// ── MEI genérico (saudação + ganchos por fato + perguntas + pós-resposta) ───────────────

add("mei_generico", "abertura", "saudacao", [
  "Oi, {primeiro_nome}!",
  "Olá, {primeiro_nome}!",
  "{saudacao_hora}, {primeiro_nome}!",
  "Olá, {primeiro_nome}! {saudacao_hora}!",
  "Oi, {primeiro_nome}! {saudacao_hora}!",
  "Olá, {primeiro_nome}, tudo bem?",
  "Oi, {primeiro_nome}, tudo bem?",
  "{saudacao_hora}, {primeiro_nome}, tudo bem?",
  "Oi, {primeiro_nome}! Passando rapidinho.",
  "Olá, {primeiro_nome}! Só um oi rápido.",
  "{saudacao_hora}, {primeiro_nome}! Desejo {semana}!",
]);

// lugar
gancho("mei_generico", [
  "Vi que você tem negócio {bairro_ou_cidade}.",
  "Tem muito empreendedor como você {bairro_ou_cidade}.",
  "Trabalhar por conta própria {bairro_ou_cidade} exige muita disposição.",
  "Seu negócio fica {bairro_ou_cidade}.",
  "Empreender {bairro_ou_cidade} não é tarefa simples.",
  "Você faz parte dos empreendedores {bairro_ou_cidade}.",
]);
// tempo de empresa
gancho("mei_generico", [
  "Seu negócio já tem {anos_empresa} de estrada.",
  "Manter um negócio aberto por {anos_empresa} mostra persistência.",
  "Já são {anos_empresa} empreendendo por conta própria.",
  "Dá para ver que seu negócio já tem {anos_empresa}.",
  "Chegar a {anos_empresa} de negócio aberto não é pouca coisa.",
  "Vi que você empreende há {anos_empresa}.",
]);
// aniversário do CNPJ no mês
gancho(
  "mei_generico",
  [
    "Seu negócio faz {anos_empresa} este mês.",
    "Vi que sua empresa faz {anos_empresa} este mês.",
    "Parabéns, seu negócio faz {anos_empresa} este mês.",
    "Seu negócio faz {anos_empresa} este mês, e isso merece reconhecimento.",
    "Seu CNPJ faz {anos_empresa} este mês.",
    "Sua empresa faz {anos_empresa} este mês, e isso não é pouco.",
  ],
  ["aniversario"],
);
// empresa nova
gancho(
  "mei_generico",
  [
    "Vi que seu negócio abriu este ano.",
    "Abrir o próprio negócio este ano foi uma decisão e tanto.",
    "Seu negócio abriu este ano, e o começo é sempre corrido.",
    "Quem abriu negócio este ano sabe como o início é puxado.",
    "Parabéns por abrir seu negócio este ano.",
    "Abrir o primeiro negócio este ano pede coragem.",
  ],
  ["novo"],
);
// nome fantasia
gancho("mei_generico", [
  "Vi o nome {fantasia} por aí.",
  "O nome {fantasia} chamou minha atenção.",
  "{fantasia} é um bom nome para um negócio.",
  "Encontrei {fantasia} entre os empreendedores da região.",
  "Você deu a {fantasia} um nome fácil de lembrar.",
  "Gostei do nome {fantasia}.",
]);
// atividade conhecida, mas fora dos segmentos
gancho("mei_generico", [
  "Vi que você trabalha com {atividade}.",
  "Você cuida de {negocio} com dedicação.",
  "Trabalhar com {atividade} pede jogo de cintura todo dia.",
  "Você toca {negocio} {bairro_ou_cidade}.",
]);
// nenhum fato
gancho("mei_generico", [
  "Quem empreende sozinho quase nunca tem hora vaga.",
  "Trabalhar por conta própria é um desafio diário.",
  "Cuidar do próprio negócio toma o dia inteiro.",
  "Empreendedor raramente tem tempo de cuidar da própria saúde.",
  "Ser dono do próprio negócio é bonito e cansativo.",
  "Quem trabalha por conta própria não tem quem cubra a falta.",
]);
perg("mei_generico", [
  "Você ainda trabalha por conta própria?",
  "Posso te fazer uma pergunta rápida?",
  "Você é quem cuida do negócio por aí?",
  "O negócio segue funcionando normalmente?",
  "Seu movimento maior é de manhã ou à tarde?",
  "Você trabalha sozinho ou tem ajuda?",
  "Dá para falar um instante com você?",
  "Você atende mais pelo WhatsApp ou pessoalmente?",
  "Tem alguém te ajudando no negócio?",
  "Você é a pessoa certa para falar do negócio?",
]);
bene("mei_generico", [
  "A MobiMedical é telemedicina: você fala com um médico por vídeo, pelo celular, sem sair de casa.",
  "A consulta é por vídeo, sem fila, e vale para você e sua família.",
  "Quem trabalha por conta própria nem sempre tem tempo de ir ao médico; aqui o atendimento é pelo celular.",
  "Você abre o atendimento no celular e conversa com o médico por vídeo, de onde estiver.",
  "A ideia é que você e sua família tenham médico à mão, sem deslocamento.",
  "Funciona pelo WhatsApp e por vídeo, sem precisar sair do trabalho por horas.",
  "É telemedicina: consulta rápida, sem fila, pensada para quem tem a rotina corrida.",
  "Para quem empreende, é um jeito simples de cuidar da saúde sem perder o dia.",
  "O atendimento é feito por médicos, por vídeo, e atende você e a sua família.",
  "Dá para consultar de casa, do trabalho ou de onde estiver, só com o celular.",
]);
pperg("mei_generico", [
  "Quer que eu te explique como funciona?",
  "Posso te contar o resumo em poucas linhas?",
  "Faz sentido para a sua rotina?",
  "Você já usou telemedicina alguma vez?",
  "Quer ver como seria para você e sua família?",
  "Posso te mandar os detalhes por aqui?",
  "Tem interesse em conhecer?",
  "Hoje, quando precisa de médico, como você faz?",
  "Você tem algum plano de saúde atualmente?",
  "Isso seria útil para você?",
]);

// ── B2B genérico ────────────────────────────────────────────────────────────────────────

add("b2b_generico", "abertura", "saudacao", [
  "Olá!",
  "Oi!",
  "{saudacao_hora}!",
  "Olá, {saudacao_hora}!",
  "Oi, {saudacao_hora}!",
  "Olá, tudo bem?",
  "Oi, tudo bem?",
  "{saudacao_hora}, tudo bem?",
  "Olá, pessoal!",
  "{saudacao_hora}, pessoal!",
  "{saudacao_hora}! Desejo {semana}!",
]);

gancho("b2b_generico", [
  "Vi que a empresa fica {bairro_ou_cidade}.",
  "Tem muita empresa pequena {bairro_ou_cidade} tocada por gente dedicada.",
  "Manter uma equipe {bairro_ou_cidade} exige muita organização.",
  "Sua empresa fica {bairro_ou_cidade}.",
  "Empreender {bairro_ou_cidade} com equipe não é tarefa simples.",
  "Você faz parte das empresas {bairro_ou_cidade}.",
]);
gancho("b2b_generico", [
  "A empresa já tem {anos_empresa} de estrada.",
  "Manter uma empresa aberta por {anos_empresa} mostra persistência.",
  "Já são {anos_empresa} com a empresa funcionando.",
  "Dá para ver que a empresa já tem {anos_empresa}.",
  "Chegar a {anos_empresa} de empresa aberta não é pouca coisa.",
  "Vi que a empresa existe há {anos_empresa}.",
]);
gancho(
  "b2b_generico",
  [
    "A empresa faz {anos_empresa} este mês.",
    "Vi que a empresa faz {anos_empresa} este mês.",
    "Parabéns, a empresa faz {anos_empresa} este mês.",
    "A empresa faz {anos_empresa} este mês, e isso merece reconhecimento.",
    "O CNPJ da empresa faz {anos_empresa} este mês.",
    "Sua empresa faz {anos_empresa} este mês, e isso não é pouco.",
  ],
  ["aniversario"],
);
gancho(
  "b2b_generico",
  [
    "Vi que a empresa abriu este ano.",
    "Abrir uma empresa este ano foi uma decisão e tanto.",
    "A empresa abriu este ano, e o começo é sempre corrido.",
    "Quem abriu empresa este ano sabe como o início é puxado.",
    "Parabéns por abrir a empresa este ano.",
    "Abrir empresa este ano e já montar equipe pede coragem.",
  ],
  ["novo"],
);
gancho("b2b_generico", [
  "Vi o nome {fantasia} por aí.",
  "O nome {fantasia} chamou minha atenção.",
  "{fantasia} é um bom nome para uma empresa.",
  "Encontrei {fantasia} entre as empresas da região.",
  "{fantasia} tem um nome fácil de lembrar.",
  "Gostei do nome {fantasia}.",
]);
gancho("b2b_generico", [
  "Vi que sua empresa trabalha com {atividade}.",
  "Você cuida de {negocio} e da equipe.",
  "Trabalhar com {atividade} pede organização e equipe afinada.",
  "Você toca {negocio} {bairro_ou_cidade}.",
]);
gancho("b2b_generico", [
  "Quem tem equipe sabe que a empresa só anda quando todos estão bem.",
  "Tocar empresa com equipe pequena exige muito de todo mundo.",
  "Cuidar de equipe toma o dia inteiro de quem administra.",
  "Gestor raramente tem tempo de cuidar da saúde de quem trabalha com ele.",
  "Ser responsável por uma equipe é uma tarefa que cansa.",
  "Quando alguém da equipe falta, o trabalho de todo mundo muda.",
]);
perg("b2b_generico", [
  "Você é a pessoa certa para falar da saúde da equipe?",
  "Quantas pessoas trabalham com você hoje?",
  "Posso te fazer uma pergunta rápida?",
  "Quem cuida da parte de pessoal por aí?",
  "A empresa segue funcionando normalmente?",
  "Dá para falar um instante com o responsável?",
  "Você é quem administra a empresa?",
  "A equipe é grande?",
  "Você segue à frente do negócio?",
  "Posso falar com quem decide sobre os benefícios da equipe?",
]);
bene("b2b_generico", [
  "A MobiMedical é telemedicina: você e seus colaboradores falam com médico por vídeo, pelo celular, sem sair de casa.",
  "Para a equipe, a consulta é por vídeo, sem fila e sem faltar o dia inteiro.",
  "O atendimento inclui atenção à saúde mental, tema que a NR-1 trouxe para a rotina das empresas.",
  "Quando alguém da equipe precisa de médico, consulta pelo celular, sem deslocamento.",
  "Os colaboradores usam pelo celular, de onde estiverem, sem pegar fila.",
  "Cuidar da equipe ajuda a empresa a seguir funcionando.",
  "É um benefício de saúde simples para o seu time, com médico por vídeo e sem deslocamento.",
  "Além da consulta por vídeo, há apoio à saúde mental da equipe, ligado à NR-1.",
  "Dá para oferecer atendimento médico aos colaboradores sem complicar a rotina da empresa.",
  "Funciona pelo WhatsApp e por vídeo, para toda a equipe.",
]);
pperg("b2b_generico", [
  "Quer que eu te explique como funciona para a equipe?",
  "Posso te contar o resumo em poucas linhas?",
  "Hoje a equipe tem algum atendimento de saúde?",
  "Faz sentido para a sua empresa?",
  "Você já ouviu falar da NR-1?",
  "Posso te mandar os detalhes por aqui?",
  "Você é quem decide sobre esse tipo de benefício?",
  "Tem interesse em conhecer?",
  "Quantas pessoas teriam o atendimento?",
  "Isso seria útil para a empresa?",
]);

// Follow-ups comerciais só entram depois que a pessoa respondeu e todas as peças aguardam
// aprovação. O campo de 24/72 horas mantém cada passo separado para o agendador.
for (const segmento of SEGMENTOS_INICIAIS) {
  const mei = segmento.audiencia === "mei";
  const complemento = mei ? "você e sua família" : "você e seus colaboradores";
  for (const horas of [24, 72] as const) {
    fup(
      segmento.slug,
      horas,
      "saudacao",
      horas === 24
        ? ["Oi, de novo!", "Olá, voltei por aqui."]
        : ["Oi, passando novamente por aqui!", "Olá, retomando nossa conversa."],
    );
    fup(segmento.slug, horas, "gancho", [
      horas === 24
        ? mei
          ? "A consulta é por vídeo, pelo celular, sem sair de casa."
          : "O atendimento é por vídeo, pelo celular, para você e seus colaboradores."
        : mei
          ? "Retomando: a consulta é por vídeo pelo celular, sem sair de casa."
          : "Retomando: o atendimento é por vídeo para você e seus colaboradores.",
      horas === 24
        ? mei
          ? "A MobiMedical conecta você a atendimento médico por vídeo."
          : "A MobiMedical oferece atendimento médico por vídeo para a equipe."
        : mei
          ? "Se preferir, explico como a MobiMedical conecta você a médicos por vídeo."
          : "Se preferir, explico como a MobiMedical atende sua equipe por vídeo.",
    ]);
    fup(segmento.slug, horas, "pergunta", [
      ...(horas === 24
        ? [
            `Quer entender como funciona para ${complemento}?`,
            `Posso explicar em poucas linhas como funciona para ${complemento}?`,
          ]
        : [
            `Quer retomar e entender como funciona para ${complemento}?`,
            `Ainda faz sentido eu explicar em poucas linhas para ${complemento}?`,
          ]),
    ]);
  }
}

/** Todas as peças iniciais, na ordem em que foram escritas (o índice vem da posição no grupo). */
export const PECAS_INICIAIS: PecaSeed[] = PECAS;

// ── Leads fictícios (prévia do editor e testes) ─────────────────────────────────────────
// Nenhum dado real: nomes inventados, CPFs obviamente falsos, empresas que não existem.

const pad2 = (n: number) => String(n).padStart(2, "0");

/**
 * Leads fictícios relativos a `agora`: os de "aniversário" abriram no mês atual há 3 anos
 * e os "novos" abriram no começo do ano corrente.
 */
export function leadsFicticios(agora: Date = new Date()): LeadInput[] {
  const ano = agora.getUTCFullYear();
  const mes = pad2(agora.getUTCMonth() + 1);
  const aniv = `${ano - 3}-${mes}-15T12:00:00Z`;
  const aniv7 = `${ano - 7}-${mes}-15T12:00:00Z`;
  const novo = `${ano}-01-02T12:00:00Z`;
  const velho = "2017-05-04T12:00:00Z";
  const medio = "2021-09-20T12:00:00Z";

  const mei = (
    razaoSocial: string,
    cnae: string,
    bairro: string | null,
    cidade: string | null,
    dataAbertura: string | null,
    nomeFantasia: string | null = null,
  ): LeadInput => ({ mei: true, razaoSocial, nomeFantasia, cnae, bairro, cidade, dataAbertura });
  const emp = (
    razaoSocial: string,
    nomeFantasia: string | null,
    cnae: string,
    bairro: string | null,
    cidade: string | null,
    dataAbertura: string | null,
  ): LeadInput => ({ mei: false, razaoSocial, nomeFantasia, cnae, bairro, cidade, dataAbertura });

  return [
    // Beleza (piloto)
    mei("ANA CLARA TESTE 11111111111", "9602501", "Batel", "Curitiba", aniv, "Espaço Ana Clara"),
    mei("MARIANA EXEMPLO LIMA 12345678901", "9602502", "Água Verde", "Curitiba", velho),
    mei("FULANA DE TAL 00000000000", "9602501", null, "Pinhais", novo),
    mei("QQQQQ WWWWW 22222222222", "9602501", "Moinhos de Vento", "Porto Alegre", medio),
    mei("JULIANA FICTICIA SOUZA 33333333333", "9602501", null, null, null),
    mei("PATRICIA MODELO 44444444444", "9602502", "Cidade Baixa", "Porto Alegre", aniv7),
    mei(
      "CAMILA EXEMPLO DIAS 55555555555",
      "9602501",
      "Centro",
      "Canoas",
      velho,
      "Studio Camila Dias",
    ),
    // Vendedor (piloto)
    mei("ROBERTO FICTICIO 66666666666", "7319003", "Portão", "Curitiba", medio),
    mei("SERGIO EXEMPLO PINTO 77777777777", "4789099", "Cabral", "Curitiba", aniv),
    mei("LUCIANA TESTE 88888888888", "7319002", null, "São José dos Pinhais", novo),
    mei("XXXXXXX YYYYYYY 99999999999", "4789099", "Menino Deus", "Porto Alegre", velho),
    mei("DEBORA MODELO ROCHA 10101010101", "7319003", null, "Gravataí", medio, "Debora Revendas"),
    mei("FABIO FICTICIO 12121212121", "4789099", null, null, null),
    // Entregador (piloto)
    mei("JOAO EXEMPLO MARTINS 13131313131", "5320202", "Pinheirinho", "Curitiba", medio),
    mei("ANTONIO TESTE 14141414141", "4930202", "Boqueirão", "Curitiba", aniv),
    mei("LEANDRO FICTICIO 15151515151", "4923001", null, "Colombo", novo),
    mei("RUBENS MODELO SILVA 16161616161", "5229099", "Navegantes", "Porto Alegre", velho),
    mei("KKKKK TTTTT 17171717171", "5320202", null, "Viamão", medio),
    mei("MARCOS EXEMPLO 18181818181", "4930201", null, null, null),
    mei("CLAUDIO TESTE ALVES 19191919191", "4923002", "Sarandi", "Porto Alegre", aniv7),
    // Restaurantes / marmitas / iFood (piloto)
    mei(
      "ADRIANA FICTICIA 20202020202",
      "5611203",
      "Santa Felicidade",
      "Curitiba",
      aniv,
      "Cantina da Adriana",
    ),
    mei(
      "PAULO EXEMPLO COSTA 21212121212",
      "5611201",
      "Rebouças",
      "Curitiba",
      velho,
      "Marmitas do Paulo",
    ),
    mei("SIMONE TESTE 23232323232", "5620104", null, "Araucária", novo),
    mei("RICARDO MODELO 24242424242", "5612100", "Bom Fim", "Porto Alegre", medio),
    mei(
      "TAIS FICTICIA MOURA 25252525252",
      "5611203",
      null,
      "Cachoeirinha",
      velho,
      "Lanches da Tais",
    ),
    mei("LOJA DO ZE 26262626262", "5611204", "Cristal", "Porto Alegre", null),
    mei("VALERIA EXEMPLO 27272727272", "5620101", null, null, medio),
    // Vestuário e varejo
    mei("NATALIA FICTICIA 28282828282", "4781400", "Xaxim", "Curitiba", aniv, "Natalia Modas"),
    mei("MARCIA EXEMPLO 29292929292", "4755503", null, "Campo Largo", novo),
    // Ensino livre, aulas e personal
    mei("BRUNO TESTE MENDES 30303030303", "8599604", "Alto da Glória", "Curitiba", velho),
    mei("CECILIA MODELO 31313131313", "9313100", null, "Novo Hamburgo", medio),
    // Obras e reformas
    mei("ANDRE FICTICIO 32323232323", "4399103", "Fazendinha", "Curitiba", medio),
    mei("HELIO EXEMPLO 33333333330", "4321500", null, "Canoas", aniv),
    // MEI genérico (CNAE fora dos segmentos)
    mei(
      "SONIA FICTICIA 34343434343",
      "4520001",
      "Capão Raso",
      "Curitiba",
      velho,
      "Oficina da Sonia",
    ),
    mei("EDUARDO TESTE 35353535353", "9511800", null, "Gravataí", novo),
    // B2B: salões
    emp("SALAO EXEMPLO LTDA", "Salão Aurora", "9602501", "Batel", "Curitiba", aniv),
    emp("BELEZA MODELO ME", null, "9602502", null, "São José dos Pinhais", velho),
    // B2B: restaurantes e padarias
    emp("RESTAURANTE FICTICIO LTDA", "Sabor da Praça", "5611201", "Água Verde", "Curitiba", medio),
    emp(
      "PADARIA TESTE EIRELI",
      "Padaria Boa Massa",
      "1091101",
      "Moinhos de Vento",
      "Porto Alegre",
      aniv,
    ),
    // B2B: mercadinhos e varejo
    emp("MERCADINHO EXEMPLO LTDA", "Mercado do Bairro", "4712100", "Cabral", "Curitiba", novo),
    emp("COMERCIO MODELO LTDA", null, "4711302", null, "Novo Hamburgo", velho),
    // B2B: transporte e frete
    emp(
      "TRANSPORTES FICTICIOS LTDA",
      "Rota Sul Fretes",
      "4930201",
      "Cidade Industrial",
      "Curitiba",
      medio,
    ),
    emp("LOGISTICA TESTE ME", null, "5229099", null, "Canoas", aniv7),
    // B2B: construção
    emp("CONSTRUTORA EXEMPLO LTDA", "Obra Forte", "4120400", "Portão", "Curitiba", velho),
    emp("REFORMAS MODELO LTDA", null, "4399103", null, "Viamão", novo),
    // B2B genérico
    emp("SERVICOS FICTICIOS LTDA", "Casa Nova Serviços", "4520001", "Centro", "Pinhais", aniv),
    emp("EMPRESA EXEMPLO LTDA", null, "9511800", null, "Cachoeirinha", medio),
  ];
}

export const LEADS_FICTICIOS: LeadInput[] = leadsFicticios();

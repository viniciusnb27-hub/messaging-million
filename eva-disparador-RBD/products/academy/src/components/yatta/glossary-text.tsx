"use client";

import { CircleHelp } from "lucide-react";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { cn } from "@/lib/utils";

type GlossaryEntry = {
  terms: string[];
  title: string;
  description: string;
};

const glossaryEntries: GlossaryEntry[] = [
  {
    terms: ["Benefício esperado"],
    title: "Benefício esperado",
    description: "É o resultado positivo que o cliente quer alcançar ao resolver uma dor. Exemplo: reduzir faltas inesperadas e organizar melhor a escala.",
  },
  {
    terms: ["SPIN Selling", "SPIN"],
    title: "SPIN",
    description: "Um jeito de conduzir a conversa com perguntas: entender o cenário, a dor, o impacto e o resultado que o cliente espera antes de falar de preço.",
  },
  {
    terms: ["Situação"],
    title: "Situação",
    description: "Perguntas para entender como o cliente funciona hoje: quantidade de pessoas, turnos, rotina e benefícios atuais.",
  },
  {
    terms: ["Impacto do problema", "Implicação"],
    title: "Impacto do problema",
    description: "É o efeito prático da dor do cliente: faltas, atrasos, custo, queda de produtividade ou dificuldade para organizar a operação.",
  },
  {
    terms: ["B2B"],
    title: "B2B",
    description: "Venda para empresas. Na MobiMedical, a proposta considera as pessoas da empresa e os desafios da operação.",
  },
  {
    terms: ["B2C"],
    title: "B2C",
    description: "Venda para a pessoa ou família que vai usar o serviço diretamente.",
  },
  {
    terms: ["Compliance"],
    title: "Compliance",
    description: "Conjunto de regras para vender com segurança, ética e dentro dos limites assistenciais e regulatórios.",
  },
  {
    terms: ["Telemedicina"],
    title: "Telemedicina",
    description: "Atendimento de saúde feito à distância por profissional habilitado. Quando necessário, o paciente é orientado a buscar atendimento presencial.",
  },
  {
    terms: ["Apoio psicológico orientativo"],
    title: "Apoio psicológico orientativo",
    description: "Acolhimento e orientação em saúde mental dentro do escopo da solução. Não é promessa de cura nem substitui uma avaliação clínica quando ela for necessária.",
  },
  {
    terms: ["Prescrição digital", "prescrição"],
    title: "Prescrição digital",
    description: "Receita emitida em formato digital pelo profissional, somente quando houver avaliação e indicação clínica.",
  },
  {
    terms: ["Encaminhamento"],
    title: "Encaminhamento",
    description: "Orientação para procurar outro profissional ou atendimento presencial quando a avaliação indicar essa necessidade.",
  },
  {
    terms: ["NR-1"],
    title: "NR-1",
    description: "Norma que trata do gerenciamento de riscos no trabalho. A solução apoia a estratégia de saúde, mas não substitui obrigações técnicas da empresa.",
  },
  {
    terms: ["PCMSO"],
    title: "PCMSO",
    description: "Programa de Controle Médico de Saúde Ocupacional. É uma obrigação técnica da empresa e não é substituído pela MobiMedical.",
  },
  {
    terms: ["PGR"],
    title: "PGR",
    description: "Programa de Gerenciamento de Riscos. É uma obrigação técnica da empresa e não é substituído pela MobiMedical.",
  },
  {
    terms: ["SST"],
    title: "SST",
    description: "Saúde e Segurança do Trabalho: área que cuida dos riscos e da saúde das pessoas no ambiente de trabalho.",
  },
  {
    terms: ["Gestão assistencial"],
    title: "Gestão assistencial",
    description: "Organização do acesso e do cuidado em saúde, com orientação, suporte humano e informações consolidadas para a empresa.",
  },
  {
    terms: ["Jornada assistencial"],
    title: "Jornada assistencial",
    description: "O caminho de cuidado da pessoa: acesso, orientação, atendimento e, quando necessário, encaminhamento para o próximo serviço adequado.",
  },
  {
    terms: ["Relatórios consolidados e anonimizados", "anonimizados"],
    title: "Relatórios anonimizados",
    description: "Informações agrupadas que mostram tendências sem revelar quem é cada pessoa. Isso protege a privacidade dos pacientes.",
  },
  {
    terms: ["Absenteísmo"],
    title: "Absenteísmo",
    description: "Faltas e ausências das pessoas no trabalho.",
  },
  {
    terms: ["Diagnóstico"],
    title: "Entender antes de propor",
    description: "Na venda, é fazer perguntas para entender o contexto, a dor e o impacto do cliente antes de apresentar produto ou preço.",
  },
  {
    terms: ["Objeções", "Objeção"],
    title: "Dúvida ou resistência",
    description: "É uma preocupação do cliente, como preço, uso pela equipe ou comparação com outro serviço. Ela deve ser investigada, não combatida com pressão.",
  },
  {
    terms: ["Follow-up"],
    title: "Retorno combinado",
    description: "Mensagem ou contato feito depois da conversa para cumprir o próximo passo combinado com o cliente.",
  },
  {
    terms: ["Oratória"],
    title: "Como você se comunica",
    description: "Clareza, ritmo, pausas, tom de voz, escuta e capacidade de explicar uma ideia de forma simples.",
  },
  {
    terms: ["Análise Transacional"],
    title: "Análise Transacional",
    description: "Uma forma de observar o tom da conversa. Na venda, a orientação é manter diálogo calmo, respeitoso e baseado em fatos e perguntas.",
  },
  {
    terms: ["CTA"],
    title: "Próximo passo",
    description: "É o convite claro para continuar a conversa, como agendar uma reunião ou montar uma simulação de proposta.",
  },
  {
    terms: ["CRM"],
    title: "CRM",
    description: "O registro organizado da conversa com o possível cliente: necessidade, produto indicado, preço, próximo passo e data de retorno.",
  },
  {
    terms: ["Lead"],
    title: "Possível cliente",
    description: "Pessoa ou empresa que demonstrou interesse e pode se tornar cliente.",
  },
  {
    terms: ["Adulto-Adulto"],
    title: "Conversa Adulto-Adulto",
    description: "Uma conversa calma, respeitosa e baseada em perguntas, fatos e próximos passos. Evita confronto e promessas.",
  },
];

const normalize = (value: string) => value.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLocaleLowerCase("pt-BR");

const glossaryByTerm = new Map(
  glossaryEntries.flatMap((entry) => entry.terms.map((term) => [normalize(term), entry] as const))
);

const termsPattern = glossaryEntries
  .flatMap((entry) => entry.terms)
  .sort((first, second) => second.length - first.length)
  .map((term) => term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
  .join("|");

const glossaryPattern = new RegExp(`(${termsPattern})`, "gi");

export function findGlossaryEntry(value: string) {
  return glossaryByTerm.get(normalize(value));
}

function GlossaryTerm({ term, entry }: { term: string; entry: GlossaryEntry }) {
  return (
    <Popover>
      <PopoverTrigger asChild>
        <button
          type="button"
          className="inline rounded-sm font-medium text-[#FFCF70] underline decoration-[#FFB620]/45 decoration-dotted underline-offset-4 transition hover:text-[#FFE19A] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#FFB620]"
          aria-label={`Entender o termo ${entry.title}`}
        >
          {term}<CircleHelp aria-hidden="true" className="ml-1 inline-block size-3 align-[-1px]" />
        </button>
      </PopoverTrigger>
      <PopoverContent className="w-[min(20rem,calc(100vw-2rem))] rounded-2xl border border-[#FFB620]/25 bg-[#0B1B31] p-4 text-slate-200" align="start">
        <p className="font-semibold text-white">{entry.title}</p>
        <p className="mt-1.5 leading-6 text-slate-300">{entry.description}</p>
      </PopoverContent>
    </Popover>
  );
}

export function GlossaryText({ children, className, interactive = true }: { children: string; className?: string; interactive?: boolean }) {
  const parts = children.split(glossaryPattern);

  return (
    <span className={cn("min-w-0", className)}>
      {parts.map((part, index) => {
        const entry = findGlossaryEntry(part);
        if (!entry) return <span key={`${part}-${index}`}>{part}</span>;
        if (!interactive) return <span key={`${part}-${index}`} className="font-medium text-[#FFCF70]">{part}</span>;
        return <GlossaryTerm key={`${part}-${index}`} term={part} entry={entry} />;
      })}
    </span>
  );
}

export function GlossaryHint({ className }: { className?: string }) {
  return <p className={cn("text-xs leading-5 text-slate-400", className)}>Termos em âmbar podem ser clicados para ver uma explicação simples.</p>;
}

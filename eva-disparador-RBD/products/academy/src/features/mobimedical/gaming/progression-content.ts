import type { GameAchievement } from "@/features/mobimedical/gaming/types";

export const gameAchievementCatalog: readonly Omit<GameAchievement, "earnedAt">[] = [
  { id: "asked-before-offering", title: "Perguntou Antes de Oferecer", description: "Conduziu o diagnóstico antes de apresentar preço." },
  { id: "operations-reader", title: "Leitor de Operações", description: "Conectou pistas da operação à necessidade comercial." },
  { id: "nr1-guardian", title: "Guardião da NR-1", description: "Explicou os limites de NR-1 e SST com segurança." },
  { id: "zero-undue-promises", title: "Zero Promessa Indevida", description: "Concluiu sem criar expectativa clínica ou regulatória incorreta." },
  { id: "clear-next-step", title: "Próximo Passo Claro", description: "Definiu participantes, objetivo e continuidade." },
  { id: "decision-map", title: "Mapa Completo do Decisor", description: "Identificou quem sente o impacto e quem participa da decisão." },
  { id: "duty-complete", title: "Plantão em Dia", description: "Concluiu os cinco desafios do Plantão Comercial." },
  { id: "objection-decoder", title: "Objeção Decodificada", description: "Concluiu as oito objeções iniciais da Arena." },
  { id: "solution-architect", title: "Arquiteto de Soluções", description: "Concluiu os três casos do Laboratório." },
];

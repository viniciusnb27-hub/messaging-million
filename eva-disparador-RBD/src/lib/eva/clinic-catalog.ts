// Ponto de entrada do front para a fonte única de especialidades, médicos,
// horários e preço da consulta com especialista. A lógica fica no _shared para
// que portal, simulador, agente de IA e Edges usem exatamente o mesmo código.
export {
  CONSULTATION_PRICE_RULES,
  consultationPrice,
  consultationPriceRule,
  formatCents,
  formatSpecialtyPrice,
  isMentalHealthSpecialty,
  isPsychologySpecialty,
  normalizeDoctors,
  normalizeSlots,
  normalizeSpecialties,
  specialtyLabel,
  type CatalogDoctor,
  type CatalogSpecialty,
  type ConsultationPriceRule,
} from "../../../supabase/functions/_shared/clinic-catalog";

/** Cache do navegador: curto, porque a lista é ao vivo da LSX. */
export const CLIENT_SPECIALTIES_STALE_MS = 5 * 60_000;
export const CLIENT_SLOTS_STALE_MS = 15_000;

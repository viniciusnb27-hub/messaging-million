/**
 * NR-1 is "em breve" (owner decision D32, 16/10/2026): its offers may exist in the
 * finance catalog but must not be activated or bound to the patient portal yet.
 */
export function isComingSoonPlan(plan: { name: string }): boolean {
  return /\bNR[\s-]?1\b/i.test(plan.name);
}

// Frente 5: texto do follow-up por template, sem LLM. Variáveis: {{nome}} e {{link}};
// o lead de anúncio também usa {{campanha}} e {{oferta}}.
export type FollowupVars = { nome?: string; link?: string; campanha?: string; oferta?: string };

const VARIABLE = /\{\{\s*(nome|link|campanha|oferta)\s*\}\}/g;

export function renderFollowupTemplate(body: string, vars: FollowupVars): string {
  return body
    .replace(VARIABLE, (_, key: keyof FollowupVars) => vars[key] ?? "")
    .replace(/[ \t]+([,.!?])/g, "$1")
    .replace(/[ \t]{2,}/g, " ")
    .trim();
}

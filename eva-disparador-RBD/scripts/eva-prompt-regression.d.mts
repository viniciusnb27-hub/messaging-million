export interface EvaRegressionConversation {
  segment: string;
  tags: string[];
  markers: string[];
}

export function responseViolations(
  conversation: EvaRegressionConversation,
  response: string,
): string[];

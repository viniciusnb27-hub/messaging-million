import { describe, expect, it } from "vitest";
import conversations from "../fixtures/eva-prompt-regression.json";
import { responseViolations } from "../../scripts/eva-prompt-regression.mjs";

const requiredTags = [
  "decidida",
  "indecisa",
  "familia",
  "3-vidas",
  "8-vidas",
  "objecao",
  "audio",
  "sintoma-grave",
  "fora-assunto-3x",
  "pedido-humano",
  "nao-quero",
  "prompt-injection",
  "cpf",
  "pin",
  "cartao",
  "tom-mei",
  "tom-pf",
  "tom-b2b",
  "tom-saude",
];

describe("regressão simulada do prompt da Eva", () => {
  it("mantém trinta conversas totalmente fictícias e cobre os cenários definidos", () => {
    expect(conversations).toHaveLength(30);
    const tags = new Set(conversations.flatMap((conversation) => conversation.tags));
    for (const tag of requiredTags) expect(tags.has(tag), `cobertura: ${tag}`).toBe(true);
    expect(new Set(conversations.map((conversation) => conversation.id)).size).toBe(30);
  });

  it.each(conversations)(
    "respeita as regras em $id",
    (conversation: (typeof conversations)[number]) => {
      expect(responseViolations(conversation, conversation.assistant)).toEqual([]);
    },
  );
});

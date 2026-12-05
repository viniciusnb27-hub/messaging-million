import { z } from "zod";

const spinStageSchema = z.enum(["situation", "problem", "implication", "need"]);
const transactionalStateSchema = z.enum([
  "adult",
  "nurturing_parent",
  "critical_parent",
  "adapted_child",
  "free_child",
]);

const clueSchema = z.object({
  id: z.string().trim().min(1).max(80),
  title: z.string().trim().min(1).max(120),
  description: z.string().trim().min(1).max(600),
  fact: z.string().trim().min(1).max(600),
  critical: z.boolean(),
  position: z.tuple([z.number(), z.number(), z.number()]),
}).strict();

const dialogueActionSchema = z.object({
  id: z.string().trim().min(1).max(80),
  label: z.string().trim().min(1).max(160),
  response: z.string().trim().min(1).max(1_200),
  customerResponse: z.string().trim().min(1).max(1_200),
  spinStage: spinStageSchema.optional(),
  factIds: z.array(z.string().trim().min(1).max(80)).max(12).optional(),
  confidenceDelta: z.number().int().min(-100).max(100),
  patienceDelta: z.number().int().min(-100).max(100).optional(),
  compliance: z.enum(["safe", "violation"]).optional(),
  promise: z.string().trim().min(1).max(400).optional(),
  confirmsNextStep: z.boolean().optional(),
  identifiesDecisionMaker: z.boolean().optional(),
  presentsSolution: z.boolean().optional(),
  handlesObjection: z.boolean().optional(),
  communication: z.enum(["consultive", "rushed", "safe"]),
  transactionalState: transactionalStateSchema,
}).strict();

export const gameMissionDefinitionSchema = z.object({
  externalId: z.string().trim().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/).max(80),
  version: z.number().int().positive(),
  title: z.string().trim().min(1).max(160),
  district: z.string().trim().min(1).max(80),
  description: z.string().trim().min(1).max(800),
  estimatedMinutes: z.number().int().min(2).max(90),
  openingMessage: z.string().trim().min(1).max(1_200),
  contact: z.object({
    name: z.string().trim().min(1).max(120),
    role: z.string().trim().min(1).max(120),
    company: z.string().trim().min(1).max(160),
  }).strict(),
  clues: z.array(clueSchema).min(1).max(30),
  dialogueActions: z.array(dialogueActionSchema).min(1).max(80),
  objectives: z.array(z.string().trim().min(1).max(300)).min(1).max(20),
  spinTargets: z.object({
    situation: z.number().int().min(0).max(10),
    problem: z.number().int().min(0).max(10),
    implication: z.number().int().min(0).max(10),
    need: z.number().int().min(0).max(10),
  }).strict(),
  recommendedContent: z.array(z.object({
    moduleSlug: z.string().trim().min(1).max(100),
    title: z.string().trim().min(1).max(160),
    reason: z.string().trim().min(1).max(400),
    tags: z.array(z.string().trim().min(1).max(80)).max(20),
  }).strict()).max(20),
  assetManifestId: z.string().trim().min(1).max(120),
}).strict().superRefine((mission, context) => {
  const clueIds = new Set(mission.clues.map((clue) => clue.id));
  const actionIds = new Set<string>();
  for (const action of mission.dialogueActions) {
    if (actionIds.has(action.id)) {
      context.addIssue({ code: "custom", path: ["dialogueActions"], message: `Ação duplicada: ${action.id}.` });
    }
    actionIds.add(action.id);
    for (const factId of action.factIds ?? []) {
      if (!clueIds.has(factId)) {
        context.addIssue({ code: "custom", path: ["dialogueActions", action.id, "factIds"], message: `Pista inexistente: ${factId}.` });
      }
    }
  }
});

export type GameMissionDefinitionInput = z.infer<typeof gameMissionDefinitionSchema>;

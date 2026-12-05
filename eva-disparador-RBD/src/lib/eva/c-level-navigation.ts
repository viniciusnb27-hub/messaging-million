import type { LucideIcon } from "lucide-react";
import {
  C_LEVEL_SPACES,
  getCLevelSpace,
  type CLevelAvailability,
  type CLevelDestination,
  type CLevelSpaceId,
} from "@/lib/eva/c-level-spaces";
import { isDemoScreenHref } from "@/lib/eva/demo-screens";
import { isHiddenWorkspaceHref, isLegacyMenuHiddenHref } from "@/lib/eva/v11/hidden-workspaces";
import {
  hasEvaV11Capability,
  hasEvaV11Flag,
  type EvaV11RuntimeContext,
} from "@/lib/eva/v11/runtime";

/**
 * Destinations a given runtime may open inside a space. Hidden placeholders
 * never show, owner-only screens need the server-confirmed owner, and the
 * capability gate mirrors the route guards so no card bounces the person back.
 */
export function getVisibleSpaceDestinations(
  spaceId: CLevelSpaceId,
  context: EvaV11RuntimeContext | null | undefined,
): CLevelDestination[] {
  const space = getCLevelSpace(spaceId);
  if (!space) return [];
  return space.items.filter(
    (item) => item.href !== space.href && !item.juntarEm && isVisibleDestination(item, context),
  );
}

function isVisibleDestination(
  item: CLevelDestination,
  context: EvaV11RuntimeContext | null | undefined,
) {
  return (
    !isHiddenWorkspaceHref(item.href) &&
    !isDemoScreenHref(item.href) &&
    !isLegacyMenuHiddenHref(item.href, context) &&
    (!item.flag || hasEvaV11Flag(context, item.flag)) &&
    (!item.ownerOnly || context?.ownerCLevel === true) &&
    hasEvaV11Capability(context, item.capability)
  );
}

/**
 * Telas juntadas a uma tela-mãe (decisão do dono de 26/10, item 14): atalhos que a tela-mãe
 * mostra, com as mesmas regras de visibilidade do hub.
 */
export function getMergedDestinations(
  parentHref: string,
  context: EvaV11RuntimeContext | null | undefined,
): CLevelDestination[] {
  return C_LEVEL_SPACES.flatMap((space) => space.items).filter(
    (item) => item.juntarEm === parentHref && isVisibleDestination(item, context),
  );
}

export type CLevelNavigationItem = CLevelDestination;

export type CLevelNavigationGroup = {
  id: string;
  label: string;
  description: string;
  icon: LucideIcon;
  actionLabel: string;
  actionHref: string;
  capability: string;
  items: readonly CLevelNavigationItem[];
};

/**
 * Search groups are a projection of `C_LEVEL_SPACES`: one group per executive
 * space, so the function search can never point somewhere the rail cannot.
 * Capabilities/RLS and Command Bus remain the authorities for every operation.
 */
export const C_LEVEL_NAVIGATION_GROUPS: readonly CLevelNavigationGroup[] = C_LEVEL_SPACES.map(
  (space) => ({
    id: space.id,
    label: space.title,
    description: space.description,
    icon: space.icon,
    actionLabel: `Abrir ${space.title}`,
    actionHref: space.href,
    capability: space.capability,
    items: space.items,
  }),
);

export type CLevelSearchContext = {
  capabilities: readonly string[];
  /** Server-confirmed owner. Owner-only screens are omitted for everyone else. */
  ownerCLevel?: boolean;
  /** Flags da empresa; destino com flag só aparece na busca se ela estiver ligada. */
  featureFlags?: Readonly<Record<string, boolean | undefined>>;
};
export type CLevelFunctionSearchResult = CLevelNavigationItem & {
  groupId: string;
  groupLabel: string;
  availability: CLevelAvailability;
};

function canAccess(capabilities: readonly string[], required?: string) {
  return !required || capabilities.includes("*") || capabilities.includes(required);
}

/** Search by human intent (chip, pipeline, payment, intelligence, MCP, ...)
 * without revealing destinations outside the runtime capability set. */
export function searchCLevelFunctions(
  query: string,
  context: CLevelSearchContext,
): CLevelFunctionSearchResult[] {
  const normalized = query.trim().toLocaleLowerCase("pt-BR");
  if (!normalized) return [];
  const tokens = normalized.split(/\s+/).filter(Boolean);
  return C_LEVEL_NAVIGATION_GROUPS.flatMap((group) => {
    const groupAccessible = canAccess(context.capabilities, group.capability);
    return group.items.flatMap((item) => {
      if (isHiddenWorkspaceHref(item.href)) return [];
      if (item.ownerOnly && !context.ownerCLevel) return [];
      if (item.flag && !context.featureFlags?.[item.flag]) return [];
      if (!groupAccessible && !canAccess(context.capabilities, item.capability)) return [];
      const haystack = [item.label, item.description, ...(item.keywords ?? [])]
        .join(" ")
        .toLocaleLowerCase("pt-BR");
      if (!tokens.every((token) => haystack.includes(token))) return [];
      return [
        {
          ...item,
          groupId: group.id,
          groupLabel: group.label,
          availability: item.availability ?? "available",
        },
      ];
    });
  });
}

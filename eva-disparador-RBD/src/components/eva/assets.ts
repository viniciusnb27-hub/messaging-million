export const evaBrandAssets = {
  wordmarkWhite: "/brand/eva/logo-eva-white.png",
  wordmarkBlue: "/brand/eva/logo-eva-blue.png",
  approvedWhite: "/brand/eva/logo-approved-white.png",
  approvedBlue: "/brand/eva/logo-approved-blue.png",
  accessBlocked: "/brand/eva/access-blocked.png",
  errorFace: "/brand/eva/error-face.png",
  favicon: "/brand/eva/favicon.png",
} as const;

export type EvaBrandAsset = keyof typeof evaBrandAssets;

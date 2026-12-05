import { gameAssetManifestSchema, type GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";

export class GameAssetError extends Error {
  constructor(
    message: string,
    readonly code: "manifest_fetch_failed" | "manifest_invalid" | "asset_load_failed",
    readonly assetUrl?: string
  ) {
    super(message);
    this.name = "GameAssetError";
  }
}

export async function loadGameAssetManifest(signal?: AbortSignal): Promise<GameAssetManifest> {
  const response = await fetch("/game/manifests/asset-manifest.json", { signal, cache: "force-cache" });
  if (!response.ok) throw new GameAssetError("Manifesto visual indisponivel.", "manifest_fetch_failed");
  const parsed = gameAssetManifestSchema.safeParse(await response.json());
  if (!parsed.success) throw new GameAssetError("Manifesto visual invalido.", "manifest_invalid");
  return parsed.data;
}

export function resolveGameAssetUrl(manifest: GameAssetManifest, assetPath: string) {
  return manifest.cdnBaseUrl ? new URL(assetPath, manifest.cdnBaseUrl).toString() : assetPath;
}

export function preloadImage(assetUrl: string, signal?: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const image = new Image();
    const cleanup = () => {
      image.onload = null;
      image.onerror = null;
      signal?.removeEventListener("abort", handleAbort);
    };
    const handleAbort = () => {
      cleanup();
      image.src = "";
      reject(new DOMException("Asset loading aborted", "AbortError"));
    };
    image.onload = () => { cleanup(); resolve(); };
    image.onerror = () => { cleanup(); reject(new GameAssetError("Imagem da cena indisponivel.", "asset_load_failed", assetUrl)); };
    signal?.addEventListener("abort", handleAbort, { once: true });
    image.src = assetUrl;
  });
}

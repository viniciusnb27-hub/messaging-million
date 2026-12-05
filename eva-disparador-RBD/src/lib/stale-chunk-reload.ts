// Depois de um deploy, os arquivos JS da versão anterior somem do servidor. Uma aba que ficou
// aberta com o código antigo pede esses arquivos ao abrir uma tela, a importação falha e o
// React.lazy guarda a falha: "Tentar novamente" não resolve e nenhuma tela nova abre até a
// pessoa recarregar a página. Aqui a página se recarrega sozinha uma vez para pegar a versão nova.

const RELOAD_KEY = "eva:stale-chunk-reload-at";
// Se a página já recarregou por isso há menos de 30 s, o erro não é de versão antiga:
// não recarrega de novo, para não entrar em loop; a tela de erro aparece.
const RELOAD_COOLDOWN_MS = 30_000;

const CHUNK_ERROR_PATTERNS = [
  /failed to fetch dynamically imported module/i,
  /error loading dynamically imported module/i,
  /importing a module script failed/i,
  /unable to preload css/i,
  /loading (css )?chunk \S+ failed/i,
];

export function isStaleChunkError(error: unknown): boolean {
  if (!error) return false;
  const name = (error as { name?: unknown }).name;
  if (name === "ChunkLoadError") return true;
  const message = String((error as { message?: unknown }).message ?? error);
  return CHUNK_ERROR_PATTERNS.some((pattern) => pattern.test(message));
}

/** Recarrega a página uma vez por janela de 30 s. Devolve true se mandou recarregar. */
export function reloadForStaleChunk(
  win: Pick<Window, "location" | "sessionStorage"> = window,
  now: number = Date.now(),
): boolean {
  try {
    const lastReload = Number(win.sessionStorage.getItem(RELOAD_KEY)) || 0;
    if (now - lastReload < RELOAD_COOLDOWN_MS) return false;
    win.sessionStorage.setItem(RELOAD_KEY, String(now));
  } catch {
    // Sem sessionStorage não há como evitar loop: não recarrega.
    return false;
  }
  win.location.reload();
  return true;
}

/** Trata o erro de carregamento de arquivo antigo; devolve true se a página vai recarregar. */
export function handleStaleChunkError(error: unknown): boolean {
  if (typeof window === "undefined" || !isStaleChunkError(error)) return false;
  return reloadForStaleChunk();
}

let installed = false;

/** O Vite avisa com o evento vite:preloadError quando falha ao pré-carregar um arquivo. */
export function installStaleChunkReload(): void {
  if (installed || typeof window === "undefined") return;
  installed = true;
  window.addEventListener("vite:preloadError", (event) => {
    if (reloadForStaleChunk()) event.preventDefault();
  });
}

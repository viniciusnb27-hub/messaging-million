import { OPEN_LEADS_STORAGE_KEY } from "@/lib/eva/vender/contract";

/** Prefixos e chaves do modo vendedor guardados no navegador (dados pessoais do atendimento). */
const VENDER_PREFIXES = ["eva.vender.", "eva.nova-venda.prefill."];
const VENDER_EXACT_KEYS = [OPEN_LEADS_STORAGE_KEY, "eva.campo.lead-rascunho"];

function clearFrom(getStorage: () => Storage) {
  try {
    const storage = getStorage();
    const keys: string[] = [];
    for (let i = 0; i < storage.length; i += 1) {
      const key = storage.key(i);
      if (key) keys.push(key);
    }
    for (const key of keys) {
      if (VENDER_EXACT_KEYS.includes(key) || VENDER_PREFIXES.some((p) => key.startsWith(p))) {
        storage.removeItem(key);
      }
    }
  } catch {
    // Storage bloqueado ou indisponível: nada guardado, nada a limpar.
  }
}

/** Apaga tudo do modo vendedor no localStorage e no sessionStorage (logout e troca de usuário). */
export function clearVenderLocalData() {
  clearFrom(() => window.localStorage);
  clearFrom(() => window.sessionStorage);
}

import { useCallback, useEffect, useRef, useState } from "react";

/** Preferência booleana guardada no navegador. Se o storage falhar, vale o padrão. */
export function usePreferenciaLocal(
  chave: string,
  padrao: () => boolean,
): [boolean, (valor: boolean | ((atual: boolean) => boolean)) => void] {
  const [valor, setValor] = useState<boolean>(() => {
    try {
      const salvo = window.localStorage.getItem(chave);
      if (salvo === "1") return true;
      if (salvo === "0") return false;
    } catch {
      // storage indisponível (aba anônima, bloqueio): usa o padrão
    }
    return padrao();
  });
  const alterar = useCallback(
    (proximo: boolean | ((atual: boolean) => boolean)) => {
      setValor((atual) => {
        const novo = typeof proximo === "function" ? proximo(atual) : proximo;
        try {
          window.localStorage.setItem(chave, novo ? "1" : "0");
        } catch {
          // sem storage, a escolha vale só nesta sessão
        }
        return novo;
      });
    },
    [chave],
  );
  return [valor, alterar];
}

/**
 * Tela cheia do editor. Tenta a Fullscreen API; sem ela (ou se o navegador negar),
 * o chamador desenha um overlay fixo. Esc também sai.
 */
export function useTelaCheia() {
  const [cheia, setCheia] = useState(false);
  const cheiaRef = useRef(false);
  cheiaRef.current = cheia;

  const sair = useCallback(() => {
    setCheia(false);
    try {
      if (document.fullscreenElement) void document.exitFullscreen?.().catch(() => undefined);
    } catch {
      // já saiu
    }
  }, []);

  const entrar = useCallback(() => {
    setCheia(true);
    try {
      // No documento inteiro, para os diálogos (que abrem no body) continuarem visíveis.
      void document.documentElement.requestFullscreen?.()?.catch(() => undefined);
    } catch {
      // navegador negou: o overlay já cobre a janela
    }
  }, []);

  useEffect(() => {
    if (!cheia) return;
    const aoTeclar = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !event.defaultPrevented) sair();
    };
    const aoMudarFullscreen = () => {
      if (cheiaRef.current && !document.fullscreenElement) setCheia(false);
    };
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    window.addEventListener("keydown", aoTeclar);
    document.addEventListener("fullscreenchange", aoMudarFullscreen);
    return () => {
      document.body.style.overflow = overflow;
      window.removeEventListener("keydown", aoTeclar);
      document.removeEventListener("fullscreenchange", aoMudarFullscreen);
    };
  }, [cheia, sair]);

  useEffect(
    () => () => {
      try {
        if (document.fullscreenElement) void document.exitFullscreen?.().catch(() => undefined);
      } catch {
        // nada a fazer
      }
    },
    [],
  );

  return { cheia, entrar, sair, alternar: () => (cheiaRef.current ? sair() : entrar()) };
}

/**
 * Abre o HTML do contrato para impressão ou "Salvar como PDF" no navegador.
 *
 * A janela precisa ser aberta no mesmo clique do usuário, antes de qualquer
 * `await`, senão o bloqueador de pop-up a impede. Por isso o fluxo é:
 * `openPrintWindow()` no clique e `printHtml()` quando o HTML fica pronto.
 * Sem janela (pop-up bloqueado), imprime por um iframe oculto.
 */

const LOADING_HTML = `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8" /><title>Gerando contrato…</title></head><body style="font:16px/1.5 Arial,sans-serif;padding:32px;color:#333">Gerando contrato…</body></html>`;

export function openPrintWindow(): Window | null {
  const target = window.open("", "_blank");
  if (!target) return null;
  try {
    target.document.open();
    target.document.write(LOADING_HTML);
    target.document.close();
  } catch {
    // A janela continua válida; o conteúdo é escrito depois.
  }
  return target;
}

function printWhenReady(target: Window, delay = 300) {
  const run = () => {
    target.focus();
    target.print();
  };
  if (target.document.readyState === "complete") target.setTimeout(run, delay);
  else target.addEventListener("load", () => target.setTimeout(run, delay), { once: true });
}

function printWithIframe(html: string) {
  const frame = document.createElement("iframe");
  frame.setAttribute("aria-hidden", "true");
  frame.title = "Impressão do contrato";
  frame.style.cssText =
    "position:fixed;right:0;bottom:0;width:0;height:0;border:0;visibility:hidden";
  frame.srcdoc = html;
  frame.addEventListener(
    "load",
    () => {
      const view = frame.contentWindow;
      if (!view) return;
      view.addEventListener("afterprint", () => frame.remove(), { once: true });
      view.focus();
      view.print();
      window.setTimeout(() => frame.remove(), 120_000);
    },
    { once: true },
  );
  document.body.appendChild(frame);
}

export function printHtml(html: string, target: Window | null) {
  if (!target || target.closed) {
    printWithIframe(html);
    return;
  }
  target.document.open();
  target.document.write(html);
  target.document.close();
  printWhenReady(target);
}

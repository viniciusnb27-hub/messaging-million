export function renderErrorPage(): string {
  return `<!doctype html>
<html lang="pt-BR">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="theme-color" content="#06111f" />
    <title>EVA | Erro</title>
    <style>
      :root {
        color-scheme: dark;
        --bg: #06111f;
        --bg-2: #071523;
        --surface: rgba(255, 255, 255, 0.045);
        --surface-strong: rgba(255, 255, 255, 0.08);
        --border: rgba(255, 255, 255, 0.1);
        --text: #edf6ff;
        --muted: rgba(237, 246, 255, 0.68);
        --primary: #31c8ce;
        --shadow: 0 24px 90px rgba(0, 0, 0, 0.36);
      }
      * { box-sizing: border-box; }
      html, body { min-height: 100%; }
      body {
        margin: 0;
        font: 16px/1.5 "Montserrat", "Avenir Next", Avenir, "Segoe UI", sans-serif;
        color: var(--text);
        background:
          radial-gradient(circle at 15% 10%, rgba(49, 200, 206, 0.14), transparent 18rem),
          radial-gradient(circle at 82% 8%, rgba(16, 185, 129, 0.09), transparent 16rem),
          linear-gradient(145deg, #030814 0%, var(--bg) 48%, var(--bg-2) 100%);
        display: grid;
        place-items: center;
        padding: 24px;
      }
      .shell {
        width: min(100%, 1080px);
        border: 1px solid var(--border);
        border-radius: 28px;
        overflow: hidden;
        background: rgba(4, 10, 18, 0.68);
        backdrop-filter: blur(24px);
        box-shadow: var(--shadow);
      }
      .grid {
        display: grid;
        grid-template-columns: 1.05fr 0.95fr;
      }
      .panel {
        position: relative;
        padding: 40px;
      }
      .panel + .panel {
        border-left: 1px solid var(--border);
      }
      .panel::before {
        content: "";
        position: absolute;
        inset: 0;
        background:
          radial-gradient(circle at 20% 18%, rgba(49, 200, 206, 0.12), transparent 18rem),
          radial-gradient(circle at 80% 12%, rgba(16, 185, 129, 0.1), transparent 14rem);
        pointer-events: none;
      }
      .content { position: relative; z-index: 1; }
      .eyebrow {
        display: inline-flex;
        gap: 8px;
        align-items: center;
        padding: 7px 12px;
        border-radius: 999px;
        border: 1px solid rgba(49, 200, 206, 0.24);
        background: rgba(49, 200, 206, 0.1);
        color: var(--primary);
        font-size: 11px;
        font-weight: 700;
        letter-spacing: 0.24em;
        text-transform: uppercase;
      }
      h1 {
        margin: 18px 0 0;
        font-size: clamp(2rem, 5vw, 3.8rem);
        line-height: 1.02;
        letter-spacing: -0.04em;
      }
      p {
        margin: 14px 0 0;
        color: var(--muted);
        max-width: 58ch;
      }
      .actions {
        display: flex;
        gap: 12px;
        flex-wrap: wrap;
        margin-top: 28px;
      }
      a, button {
        font: inherit;
        cursor: pointer;
        border: 0;
        text-decoration: none;
        border-radius: 16px;
        padding: 12px 18px;
        display: inline-flex;
        align-items: center;
        justify-content: center;
        gap: 10px;
        transition: transform 160ms ease, background 160ms ease, border-color 160ms ease, color 160ms ease;
      }
      a:hover, button:hover { transform: translateY(-1px); }
      .primary {
        background: linear-gradient(135deg, #31c8ce, #65d9dc);
        color: #04111d;
        font-weight: 700;
      }
      .secondary {
        border: 1px solid var(--border);
        background: var(--surface);
        color: var(--text);
      }
      .logo {
        display: inline-flex;
        align-items: center;
        justify-content: center;
        width: 72px;
        height: 72px;
        border-radius: 22px;
        border: 1px solid var(--border);
        background: var(--surface);
        box-shadow: 0 18px 44px rgba(0, 0, 0, 0.28);
      }
      .logo img {
        display: block;
        width: 44px;
        height: 44px;
        object-fit: contain;
      }
      .hero {
        display: grid;
        gap: 18px;
      }
      .card {
        border: 1px solid var(--border);
        border-radius: 24px;
        background: var(--surface);
        padding: 22px;
      }
      .card h2 {
        margin: 12px 0 0;
        font-size: 20px;
      }
      .muted {
        margin-top: 10px;
        color: var(--muted);
      }
      .meta {
        margin-top: 18px;
        display: grid;
        grid-template-columns: repeat(2, minmax(0, 1fr));
        gap: 12px;
      }
      .meta > div {
        border: 1px solid var(--border);
        border-radius: 18px;
        background: rgba(255, 255, 255, 0.03);
        padding: 14px;
      }
      .meta span {
        display: block;
        font-size: 12px;
        letter-spacing: 0.18em;
        text-transform: uppercase;
        color: var(--muted);
      }
      .meta strong {
        display: block;
        margin-top: 6px;
        font-size: 14px;
      }
      .illustration {
        display: flex;
        align-items: center;
        justify-content: center;
        min-height: 100%;
      }
      .illustration img {
        width: min(100%, 320px);
        height: auto;
        object-fit: contain;
        filter: drop-shadow(0 18px 40px rgba(0, 0, 0, 0.35));
      }
      @media (max-width: 900px) {
        body { padding: 16px; }
        .grid { grid-template-columns: 1fr; }
        .panel { padding: 28px; }
        .panel + .panel { border-left: 0; border-top: 1px solid var(--border); }
        .meta { grid-template-columns: 1fr; }
      }
    </style>
  </head>
  <body>
    <main class="shell">
      <div class="grid">
        <section class="panel">
          <div class="content hero">
            <div class="eyebrow">EVA • operação protegida</div>
            <div class="logo" aria-hidden="true">
              <img src="/brand/eva/logo-eva-white.png" alt="" />
            </div>
            <div>
              <h1>Esta página não carregou</h1>
              <p>
                O painel encontrou uma falha inesperada. Você pode tentar novamente ou voltar ao início para continuar a navegação.
              </p>
            </div>
            <div class="actions">
              <button class="primary" onclick="location.reload()">Tentar novamente</button>
              <a class="secondary" href="/">Ir para o início</a>
            </div>
            <div class="meta">
              <div>
                <span>Status</span>
                <strong>Recuperação disponível</strong>
              </div>
              <div>
                <span>Modo</span>
                <strong>Dark only</strong>
              </div>
            </div>
          </div>
        </section>
        <section class="panel">
          <div class="content illustration">
            <img src="/brand/eva/error-face.png" alt="" />
          </div>
        </section>
      </div>
    </main>
  </body>
</html>`;
}

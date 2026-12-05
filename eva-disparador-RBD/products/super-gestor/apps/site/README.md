# Site público — Celomar Automóveis (celomarautomoveis.com)

Site estático (HTML, CSS e JavaScript puro, sem build e sem dependências).
A plataforma de gestão fica em `https://gestao.celomarautomoveis.com` (apps/web).

## Arquivos

- `config.js`: **único arquivo a editar** (WhatsApp, telefone, e-mail, endereço,
  horário, URL da vitrine e links da plataforma). Campos com `A DEFINIR` não
  aparecem; no lugar do número fica só o botão "Fale conosco".
- `index.html`, `privacidade.html` (LGPD), `404.html`, `styles.css`, `app.js`.
- `.htaccess`: HTTPS, `www` → domínio principal, atalhos `/segunda-via` e
  `/login` para a plataforma, cache e cabeçalhos de segurança (CSP liberando só
  `*.supabase.co` para a vitrine e as fotos).
- `assets/`: logo, ícones e imagem de compartilhamento (`og-image.jpg`).

## Vitrine

`app.js` chama a Edge Function pública `public-showcase`
(`GET <showcaseUrl>?tenant=celomar-patrimonio`). Ela devolve só veículos
DISPONIVEL com preço anunciado e foto de capa com URL assinada de 1 hora; o CORS
aceita `https://celomarautomoveis.com`, `https://www.celomarautomoveis.com` e
localhost. Sem carros, o site mostra "Novos veículos em breve"; com falha, um
aviso com "Tentar novamente".

Ao criar o projeto Supabase de produção, troque só `showcaseUrl` em `config.js`.

## Publicar na Hostinger

1. Envie o **conteúdo** desta pasta (inclusive `.htaccess`, sem este README) para
   `public_html` do domínio `celomarautomoveis.com`.
2. Ative o SSL do domínio no hPanel.
3. Para trocar contato ou endereço, edite `config.js` e envie só ele (cache de
   5 minutos). Ao mudar `styles.css` ou `app.js`, troque o `?v=` nos HTMLs.

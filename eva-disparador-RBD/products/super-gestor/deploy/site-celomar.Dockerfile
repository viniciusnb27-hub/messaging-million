# Site público do Celomar Automóveis (celomarautomoveis.com).
# Estático, sem build: só copia apps/site para o nginx.
# Contexto de build: products/super-gestor.
FROM nginx:1.27-alpine
RUN rm -f /etc/nginx/conf.d/default.conf
COPY deploy/site-security-headers.inc /etc/nginx/conf.d/site-security-headers.inc
COPY deploy/site-celomar.nginx.conf /etc/nginx/conf.d/site.conf
COPY apps/site/ /usr/share/nginx/html/
RUN rm -f /usr/share/nginx/html/.htaccess /usr/share/nginx/html/README.md \
  && nginx -t
EXPOSE 80

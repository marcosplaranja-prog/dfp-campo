# Aplicativo DFP Campo (PWA estático) servido por nginx. O config.js é gerado no start a partir do ambiente.
FROM nginx:1.27-alpine
RUN rm -f /etc/nginx/conf.d/default.conf
COPY deploy/app/nginx.conf /etc/nginx/conf.d/dfp.conf
COPY app/ /usr/share/nginx/html/
COPY supabase/templates/ /usr/share/nginx/html/templates/
COPY deploy/app/gerar-config.sh /docker-entrypoint.d/40-dfp-config.sh
RUN chmod +x /docker-entrypoint.d/40-dfp-config.sh \
 && rm -f /usr/share/nginx/html/config.exemplo.js /usr/share/nginx/html/_headers \
 && rm -rf /usr/share/nginx/html/estilos
EXPOSE 8080

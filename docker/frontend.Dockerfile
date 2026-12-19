FROM node:22-alpine@sha256:1314fb30ec37592d5845e5a160d522c0e680972aa534549940b8d73bde88481a AS build
WORKDIR /workspace

COPY services/vault-web/frontend /workspace

# Build-time environment aligned to reverse proxy paths.
RUN cat > src/environments/environment.ts <<'EOT'
export const environment = {
  production: true,
  mainHostAddress: window.location.origin,
  mainApiUrl: '/api',
  cloudServiceApiUrl: '/cloud-api',
};
EOT

RUN npm ci
RUN npm run build

FROM nginx:1.31.11-alpine@sha256:25a0ee122bb000ec1286aa01f6dd34c8e01fb1a2c730e723398c513093cdc2c8
COPY docker/nginx/default.conf /etc/nginx/templates/default.conf.template
COPY docker/nginx/entrypoint.sh /entrypoint.sh
COPY --from=build /workspace/dist/frontend/browser /usr/share/nginx/html
RUN chmod +x /entrypoint.sh

EXPOSE 80
ENTRYPOINT ["/entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]

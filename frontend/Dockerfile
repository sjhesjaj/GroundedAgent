# GroundedAgent web image: build the Vue app, serve it with nginx.
#
#   docker build -t groundedagent-web:dev frontend
#
# nginx config (reverse proxy of /api and /auth to the API) is provided at run
# time: docker-compose mounts deploy/nginx.conf, k8s mounts a ConfigMap.
FROM node:22-alpine AS build
WORKDIR /src
RUN corepack enable
COPY package.json pnpm-lock.yaml ./
RUN pnpm install --frozen-lockfile
COPY . .
# Show the one-click demo accounts on the login page (demo build only).
ARG VITE_DEMO_ACCOUNTS=true
ENV VITE_DEMO_ACCOUNTS=${VITE_DEMO_ACCOUNTS}
RUN pnpm run build

FROM nginx:1.27-alpine
COPY --from=build /src/dist /usr/share/nginx/html
EXPOSE 80

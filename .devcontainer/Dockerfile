# Contained agent workspace: tools are baked in so the container can run with no-new-privileges and all capabilities dropped.
# Pin the base image by digest in your own fork (docker buildx imagetools inspect <tag>) for reproducible, reviewable builds.
FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends jq shellcheck openssl curl ca-certificates git \
 && rm -rf /var/lib/apt/lists/*
# Only the audit directory belongs to the agent user; its parent stays root-owned so seals cannot be placed beside the log.
RUN mkdir -p /var/lib/open-factory/audit && chown vscode:vscode /var/lib/open-factory/audit && chmod 700 /var/lib/open-factory/audit

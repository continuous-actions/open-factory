# Contained agent workspace: tools are baked in so the container can run with no-new-privileges and all capabilities dropped.
FROM mcr.microsoft.com/devcontainers/base:ubuntu
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends jq shellcheck openssl curl ca-certificates git \
 && rm -rf /var/lib/apt/lists/*
# A named volume mounted here inherits this owner, so the audit hook can write without root.
RUN mkdir -p /var/lib/open-factory/audit && chown -R vscode:vscode /var/lib/open-factory && chmod 700 /var/lib/open-factory/audit

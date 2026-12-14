# The provider image: the pinned Claude Code and Codex CLIs, the invoker that runs one of them for
# the Lockstep service, the tool bridge it starts as its only tool source, and the egress boundary
# (run as its own container) that is its only way out. Built by scripts/provider-image; the
# launcher runs one container of it per provider account, with that account's sign-in volume
# (/auth) and the account's own folder of the exchange volume shared with the service (/exchange).
# Nothing here holds a credential.
#
# Claude Code is the platform package of @anthropic-ai/claude-code 2.1.312 (the standalone native
# build), its tarball checked against the registry's published SHA-512 integrity before it is
# unpacked; no package manager runs. Codex is OpenAI's official standalone build of codex-cli
# 0.177.4 (the release's musl binary for the architecture), its archive checked against the
# SHA-256 recorded here before it is unpacked. Claude Code is Anthropic's proprietary software and
# Codex is OpenAI's (Apache-2.0); this image is built and used locally only and is never published.
#
# Codex's model catalog is the one bundled with the binary (codex debug models --bundled, offline),
# rewritten so no model is offered Codex's own tools: no JavaScript or shell execution (tool_mode
# "direct", node_repl_disabled), no patch tool, no agents of its own, no experimental tools, no
# tool search (the tool bridge's tools are given directly), and no skill, plugin or app
# instructions.
FROM debian:bookworm-slim@sha256:7c7b2c966bc9ee8cedfeef67e0e279108992c77681fa595db4a9d65c06ccc587 AS download

ARG TARGETARCH
RUN apt-get update \
      && apt-get install -y --no-install-recommends ca-certificates curl openssl \
      && apt-get clean \
      && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    case "$TARGETARCH" in \
      arm64) platform=linux-arm64; integrity=sha512-2BYrAYcr5q9mG/7qD8NN8Mnh8YLvW1cj6O9WjLXHh4OoraA+vjwAYkP7dMyGXQ/nQW/ydw483j8G91dmsMBXPA== ;; \
      amd64) platform=linux-x64; integrity=sha512-oj55HL9uasLWzym5eZNgC8xyk0N0H4hw8WdN0DeDuAlquhs2d4hhkQVZcRKvJarBB37IU9bbEGXZwtuhsex6EQ== ;; \
      *) echo "unsupported architecture $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/cli.tgz \
      "https://registry.npmjs.org/@anthropic-ai/claude-code-$platform/-/claude-code-$platform-2.1.312.tgz"; \
    got="sha512-$(openssl dgst -sha512 -binary /tmp/cli.tgz | base64 -w 0)"; \
    [ "$got" = "$integrity" ] || { echo "integrity mismatch: $got" >&2; exit 1; }; \
    tar -xzf /tmp/cli.tgz -C /tmp package/claude; \
    install -m 0755 /tmp/package/claude /usr/local/bin/claude
RUN set -eu; \
    case "$TARGETARCH" in \
      arm64) target=aarch64-unknown-linux-musl; sha256=191243322a421a9d6004051abae7258438566b726ac748d91a10c6aaf01bfeff ;; \
      amd64) target=x86_64-unknown-linux-musl; sha256=ce7f935d57c42f85e579062da33705e99bd1f88dd174d2abd866db077e63d22c ;; \
      *) echo "unsupported architecture $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/codex.tgz \
      "https://github.com/openai/codex/releases/download/rust-v0.177.4/codex-$target.tar.gz"; \
    echo "$sha256  /tmp/codex.tgz" | sha256sum -c -; \
    tar -xzf /tmp/codex.tgz -C /tmp "codex-$target"; \
    install -m 0755 "/tmp/codex-$target" /usr/local/bin/codex
RUN set -eu; \
    mkdir -p /tmp/codex-home; \
    CODEX_HOME=/tmp/codex-home HOME=/tmp /usr/local/bin/codex debug models --bundled > /tmp/models.json; \
    sed -e 's/"tool_mode":"[a-z_]*"/"tool_mode":"direct"/g' \
        -e 's/"apply_patch_tool_type":"[a-z_]*"/"apply_patch_tool_type":null/g' \
        -e 's/"multi_agent_version":"[a-z0-9_]*"/"multi_agent_version":null/g' \
        -e 's/"experimental_supported_tools":\[[^]]*\]/"experimental_supported_tools":[]/g' \
        -e 's/"node_repl_disabled":false/"node_repl_disabled":true/g' \
        -e 's/"supports_search_tool":true/"supports_search_tool":false/g' \
        -e 's/"include_skills_usage_instructions":true/"include_skills_usage_instructions":false/g' \
        -e 's/"include_plugin_usage_instructions":true/"include_plugin_usage_instructions":false/g' \
        -e 's/"include_apps_usage_instructions":true/"include_apps_usage_instructions":false/g' \
        /tmp/models.json > /tmp/codex-catalog.json; \
    ! grep -q '"tool_mode":"code_mode' /tmp/codex-catalog.json; \
    ! grep -q '"apply_patch_tool_type":"' /tmp/codex-catalog.json; \
    ! grep -q '"multi_agent_version":"' /tmp/codex-catalog.json

FROM debian:bookworm-slim@sha256:7c7b2c966bc9ee8cedfeef67e0e279108992c77681fa595db4a9d65c06ccc587

RUN apt-get update \
      && apt-get install -y --no-install-recommends ca-certificates python3 \
      && apt-get clean \
      && rm -rf /var/lib/apt/lists/*
COPY --from=download /usr/local/bin/claude /usr/local/bin/claude
COPY --from=download /usr/local/bin/codex /usr/local/bin/codex
COPY --from=download /tmp/codex-catalog.json /opt/lockstep/codex-catalog.json
COPY --chmod=0755 invoker tool-bridge egress /opt/lockstep/
ENV LANG=C.UTF-8 \
    TZ=UTC
CMD ["/opt/lockstep/invoker"]

# syntax=docker/dockerfile:1.9

# ── Stage 0: Frontend build ─────────────────────────────────────
FROM node:22-alpine AS web-builder
WORKDIR /web
COPY web/package.json web/package-lock.json* ./
RUN npm ci --ignore-scripts 2>/dev/null || npm install --ignore-scripts
COPY web/ .
# api-generated.ts is produced by `cargo web gen-api` at dev time and is
# gitignored. Create a minimal stub so tsc can compile without a live gateway.
RUN echo "export type paths = Record<string, unknown>; export type components = { schemas: Record<string, unknown> };" \
    > src/lib/api-generated.ts
RUN npm run build

# ── Stage 1: Build ────────────────────────────────────────────
FROM rust:1.94-slim@sha256:da9dab7a6b8dd428e71718402e97207bb3e54167d37b5708616050b1e8f60ed6 AS builder

WORKDIR /app
ARG ZEROCLAW_CARGO_FEATURES="channel-lark,whatsapp-web,memory-postgres"

# Install build dependencies
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y \
        pkg-config \
    && rm -rf /var/lib/apt/lists/*

# 1. Copy manifests to cache dependencies
COPY Cargo.toml Cargo.lock ./
# Copy every workspace-member manifest in one glob — adding or removing a crate
# no longer requires editing this file.  --parents preserves the
# crates/<name>/Cargo.toml directory structure.
# aardvark-sys has an implicit build script (build.rs at its crate root) that
# Cargo must compile during the dependency pre-fetch step; copy it explicitly.
COPY crates/aardvark-sys/Cargo.toml crates/aardvark-sys/Cargo.toml
COPY crates/robot-kit/Cargo.toml crates/robot-kit/Cargo.toml
COPY crates/zeroclaw-api/Cargo.toml crates/zeroclaw-api/Cargo.toml
COPY crates/zeroclaw-channels/Cargo.toml crates/zeroclaw-channels/Cargo.toml
COPY crates/zeroclaw-config/Cargo.toml crates/zeroclaw-config/Cargo.toml
COPY crates/zeroclaw-gateway/Cargo.toml crates/zeroclaw-gateway/Cargo.toml
COPY crates/zeroclaw-hardware/Cargo.toml crates/zeroclaw-hardware/Cargo.toml
COPY crates/zeroclaw-infra/Cargo.toml crates/zeroclaw-infra/Cargo.toml
COPY crates/zeroclaw-macros/Cargo.toml crates/zeroclaw-macros/Cargo.toml
COPY crates/zeroclaw-memory/Cargo.toml crates/zeroclaw-memory/Cargo.toml
COPY crates/zeroclaw-plugins/Cargo.toml crates/zeroclaw-plugins/Cargo.toml
COPY crates/zeroclaw-providers/Cargo.toml crates/zeroclaw-providers/Cargo.toml
COPY crates/zeroclaw-runtime/Cargo.toml crates/zeroclaw-runtime/Cargo.toml
COPY crates/zeroclaw-tool-call-parser/Cargo.toml crates/zeroclaw-tool-call-parser/Cargo.toml
COPY crates/zeroclaw-tools/Cargo.toml crates/zeroclaw-tools/Cargo.toml
COPY crates/zeroclaw-tui/Cargo.toml crates/zeroclaw-tui/Cargo.toml
COPY crates/aardvark-sys/build.rs crates/aardvark-sys/build.rs
# apps/tauri: .dockerignore whitelists only Cargo.toml; src and build.rs are stubbed below.
COPY apps/tauri/Cargo.toml apps/tauri/Cargo.toml
# tools/ and xtask/ are workspace members; copy their manifests too.
COPY tools/fill-translations/Cargo.toml tools/fill-translations/Cargo.toml
COPY xtask/Cargo.toml xtask/Cargo.toml
# Create dummy targets for all workspace members so manifest parsing succeeds.
RUN mkdir -p src benches apps/tauri/src tools/fill-translations/src xtask/src \
    && echo "fn main() {}" > src/main.rs \
    && echo "" > src/lib.rs \
    && echo "fn main() {}" > benches/agent_benchmarks.rs \
    && echo "fn main() {}" > apps/tauri/src/main.rs \
    && echo "fn main() {}" > apps/tauri/build.rs \
    && echo "fn main() {}" > tools/fill-translations/src/main.rs \
    && mkdir -p xtask/src/bin \
    && echo "fn main() {}" > xtask/src/main.rs \
    && echo "fn main() {}" > xtask/src/bin/mdbook.rs \
    && echo "fn main() {}" > xtask/src/bin/fluent.rs \
    && echo "fn main() {}" > xtask/src/bin/web.rs \
    && mkdir -p src/bin \
    && echo "fn main() {}" > src/bin/zeroclaw-acp-bridge.rs \
    && for d in crates/*/; do mkdir -p "${d}src" && printf '' > "${d}src/lib.rs"; done
RUN --mount=type=cache,id=zeroclaw-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=zeroclaw-cargo-git,target=/usr/local/cargo/git,sharing=locked \
    --mount=type=cache,id=zeroclaw-target,target=/app/target,sharing=locked \
    if [ -n "$ZEROCLAW_CARGO_FEATURES" ]; then \
      cargo build --release --locked --features "$ZEROCLAW_CARGO_FEATURES"; \
    else \
      cargo build --release --locked; \
    fi
RUN rm -rf src benches

# 2. Copy real source for the whole workspace (sub-crates were built from stubs above)
COPY src/ src/
COPY benches/ benches/
COPY *.rs .
COPY crates/ crates/
COPY tools/ tools/
COPY xtask/ xtask/
RUN touch src/main.rs
RUN --mount=type=cache,id=zeroclaw-cargo-registry,target=/usr/local/cargo/registry,sharing=locked \
        --mount=type=cache,id=zeroclaw-cargo-git,target=/usr/local/cargo/git,sharing=locked \
        --mount=type=cache,id=zeroclaw-target,target=/app/target,sharing=locked \
        rm -rf target/release/.fingerprint/zeroclawlabs-* \
                     target/release/deps/zeroclawlabs-* \
                     target/release/incremental/zeroclawlabs-* \
                     target/release/.fingerprint/zeroclaw_* \
                     target/release/deps/libzeroclaw_* \
                     target/release/.fingerprint/robot_kit-* \
                     target/release/.fingerprint/aardvark_sys-* \
                     target/release/.fingerprint/fill_translations-* \
                     target/release/.fingerprint/xtask-* && \
        if [ -n "$ZEROCLAW_CARGO_FEATURES" ]; then \
            cargo build --release --locked --features "$ZEROCLAW_CARGO_FEATURES"; \
        else \
            cargo build --release --locked; \
        fi && \
        cp target/release/zeroclaw /app/zeroclaw && \
        strip /app/zeroclaw
RUN size=$(stat -c%s /app/zeroclaw) && \
    if [ "$size" -lt 1000000 ]; then echo "ERROR: binary too small (${size} bytes), likely dummy build artifact" && exit 1; fi

# Prepare runtime directory structure and default config inline (no extra stage)
RUN mkdir -p /zeroclaw-data/.zeroclaw /zeroclaw-data/workspace /zeroclaw-data/workspace/skills && \
    printf '%s\n' \
        'workspace_dir = "/zeroclaw-data/workspace"' \
        'config_path = "/zeroclaw-data/.zeroclaw/config.toml"' \
        'api_key = ""' \
        'default_provider = "openrouter"' \
        'default_model = "anthropic/claude-sonnet-4.6"' \
        'default_temperature = 0.7' \
        '' \
        '[memory]' \
        'backend = "postgres"' \
        'auto_save = true' \
        'embedding_provider = "none"' \
        'vector_weight = 0.7' \
        'keyword_weight = 0.3' \
        '' \
        '[storage.provider.config]' \
        'provider = "postgres"' \
        'db_url = ""' \
        'schema = "public"' \
        'table = "memories"' \
        'connect_timeout_secs = 15' \
        '' \
        '[gateway]' \
        'port = 42617' \
        'host = "0.0.0.0"' \
        'allow_public_bind = true' \
        'require_pairing = false' \
        'password = ""' \
        'web_dist_dir = "/zeroclaw-data/web/dist"' \
        '' \
        '[autonomy]' \
        'level = "supervised"' \
        'workspace_only = true' \
        'allowed_commands = ["git", "curl", "ls", "cat", "grep", "python3", "node", "npm"]' \
        'forbidden_paths = ["/etc", "/root", "/proc", "/sys", "~/.ssh", "~/.gnupg", "~/.aws"]' \
        'auto_approve = ["file_read", "file_write", "file_edit", "memory_recall", "memory_store", "web_search_tool", "web_fetch", "calculator", "glob_search", "content_search", "image_info", "weather", "git_operations"]' \
        '' \
        '[runtime]' \
        'kind = "native"' \
        '' \
        '[tunnel]' \
        'provider = "none"' \
        '' \
        '[secrets]' \
        'encrypt = true' \
        '' \
        '[skills]' \
        'open_skills_enabled = true' \
        'open_skills_dir = "/zeroclaw-data/workspace/skills"' \
        'prompt_injection_mode = "compact"' \
        > /zeroclaw-data/.zeroclaw/config.toml && \
    chown -R 65534:65534 /zeroclaw-data

RUN apt-get update && apt-get install -y git && \
    git clone --depth=1 https://github.com/zeroclaw-labs/zeroclaw-skills.git \
    /zeroclaw-data/workspace/skills && \
    rm -rf /zeroclaw-data/workspace/skills/.git && \
    apt-get remove -y git && \
    apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*

# ── Stage 2: Development Runtime (Debian) ────────────────────
FROM debian:trixie-slim@sha256:f6e2cfac5cf956ea044b4bd75e6397b4372ad88fe00908045e9a0d21712ae3ba AS dev

# Install essential runtime dependencies only (use docker-compose.override.yml for dev tools)
RUN apt-get update && apt-get install -y \
    ca-certificates \
    curl \
    git \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /zeroclaw-data /zeroclaw-data
COPY --from=builder /app/zeroclaw /usr/local/bin/zeroclaw
COPY --from=web-builder /web/dist /zeroclaw-data/web/dist

# Overwrite minimal config with DEV template (Ollama defaults)
COPY dev/config.template.toml /zeroclaw-data/.zeroclaw/config.toml
RUN mkdir -p /zeroclaw-data/workspace/skills && \
    chown -R 65534:65534 /zeroclaw-data

# Environment setup
# Ensure UTF-8 locale so CJK / multibyte input is handled correctly
ENV LANG=C.UTF-8
# Use consistent workspace path
ENV ZEROCLAW_WORKSPACE=/zeroclaw-data/workspace
ENV HOME=/zeroclaw-data
# Defaults for local dev (Ollama) - matches config.template.toml
ENV PROVIDER="ollama"
ENV ZEROCLAW_MODEL="llama3.2"
ENV ZEROCLAW_GATEWAY_PORT=42617

# Note: API_KEY is intentionally NOT set here to avoid confusion.
# It is set in config.toml as the Ollama URL.

WORKDIR /zeroclaw-data
USER 65534:65534
EXPOSE 42617
HEALTHCHECK --interval=60s --timeout=10s --retries=3 --start-period=10s \
    CMD ["zeroclaw", "status", "--format=exit-code"]
ENTRYPOINT ["zeroclaw"]
CMD ["daemon"]

# ── Stage 3: Production Runtime (Distroless) ─────────────────
FROM gcr.io/distroless/cc-debian13:nonroot@sha256:84fcd3c223b144b0cb6edc5ecc75641819842a9679a3a58fd6294bec47532bf7 AS release

COPY --from=builder /app/zeroclaw /usr/local/bin/zeroclaw
COPY --from=builder /zeroclaw-data /zeroclaw-data
COPY --from=web-builder /web/dist /zeroclaw-data/web/dist

# Environment setup
ENV ZEROCLAW_WORKSPACE=/zeroclaw-data/workspace
ENV HOME=/zeroclaw-data
ENV ZEROCLAW_GATEWAY_PORT=42617
ENV LANG=C.UTF-8

# API_KEY must be provided at runtime!

WORKDIR /zeroclaw-data
USER 65534:65534
EXPOSE 42617
HEALTHCHECK --interval=30s --timeout=10s --retries=3 --start-period=15s \
    CMD ["zeroclaw", "status", "--format=exit-code"]
ENTRYPOINT ["zeroclaw"]
CMD ["daemon"]

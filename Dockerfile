# syntax=docker/dockerfile:1

# Images, each pinned by tag and multi-arch index digest. Keep each reference a
# plain image:tag@sha256:digest, with no ARG in it, so Dependabot can update it.
FROM ghcr.io/jqlang/jq:1.8.2@sha256:b9c68867e5766576263a222e91db3de422d802069c7af70440e667a95344e486 AS jq
FROM mikefarah/yq:4.54.3@sha256:7834187596ad56fd5a81436114e0b0b9dd54c91bb43946d1f7145b2be5f9c3d2 AS yq
FROM ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3 AS betterleaks
FROM ghcr.io/amacneil/dbmate:2.38.2@sha256:fb4fe7cabfe98cf864d63ce083867f3c303a8c1a022fcd69081439425706e909 AS dbmate
FROM ghcr.io/joshrotenberg/adrs:0.13.0@sha256:7858d9917c73b3d65f54a685d7424d2bf15fcc2da79fc09ff0444bc732aed44c AS adrs
FROM mvdan/shfmt:v3.15.0@sha256:4c931dbe323812524e4ca7bd8d845eca0733067ad89123d518d2a4aa5c886a25 AS shfmt
FROM ghcr.io/astral-sh/uv:0.13.12@sha256:9a080616fc96583cc7014041433121eec66b0e00d255a25b4d9ba81397716fbb AS uv

# rustup and Rust from the Rust project's official image, at the image's paths,
# plus clippy and rustfmt, which its minimal profile leaves out. The toolchain is
# the image's exact release, so a new Rust arrives with the image's next digest
# rather than `rustup update`. The image leaves both directories world-writable.
FROM rust:1.100-slim-trixie@sha256:391b75c3f92c9be38199a8c5b93a4e05394f1b33e288aac99f327706f918a578 AS rust
RUN rustup component add clippy rustfmt \
 && chmod -R go-w "$RUSTUP_HOME" "$CARGO_HOME"

FROM fedora:45@sha256:a7d72ba2745b100a3351087472e5ee7b2450af7cf331e7673007e3817612839c AS base

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN dnf install -y --setopt=install_weak_deps=False \
      git \
      glibc-langpack-en \
 && dnf clean all

ENV LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    LANGUAGE=en_US:en

# UID/GID 1000 matches OpenShell's default non-root fallback when an image
# declares no USER. Its home is /sandbox, which is also OpenShell's default
# read-write Landlock directory.
RUN groupadd --gid 1000 sandbox \
 && useradd --uid 1000 --gid 1000 --home-dir /sandbox --create-home --shell /bin/bash sandbox

# Install the agent CLIs as the sandbox user in a build stage so the final stage
# never sets USER (keeping OCI Config.User empty: root in GitHub Actions,
# UID/GID 1000 in OpenShell). One layer per tool, so changing one version
# doesn't re-download the others.
FROM base AS agents

USER sandbox
WORKDIR /sandbox

# Each installer puts its launcher in ~/.local/bin, which Fedora's default
# ~/.bashrc already puts on PATH. Having it on PATH during the install keeps
# the Claude and Codex installers from adding it to the shell profile.

# "latest", "stable", or a specific version.
ARG CLAUDE_VERSION=latest
RUN export PATH="$HOME/.local/bin:$PATH" \
 && curl -fsSL https://claude.ai/install.sh | bash -s -- "$CLAUDE_VERSION"

# "latest" or a specific version.
ARG CODEX_VERSION=latest
RUN export PATH="$HOME/.local/bin:$PATH" \
 && curl -fsSL https://chatgpt.com/codex/install.sh \
    | CODEX_RELEASE="$CODEX_VERSION" CODEX_NON_INTERACTIVE=1 sh \
 && rm -rf "$HOME/.codex/tmp"  # helper links from the installer's codex run; stale at runtime

# Always installs the latest release; the installer has no version option. It
# appends a PATH line to ~/.bashrc and ~/.bash_profile even when ~/.local/bin is
# already on PATH, so put the untouched defaults back.
RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
 && cp /etc/skel/.bashrc /etc/skel/.bash_profile "$HOME/"

# Final image: never sets USER, so GitHub Actions container jobs run as root and
# OpenShell falls back to UID/GID 1000 (sandbox).
FROM base

# Common CI/agent utilities, Python 3, networking tools, Node's libatomic
# runtime dependency, and native build toolchain (C/C++, clang/lld, CMake,
# OpenSSL headers) in one dnf layer.
RUN dnf install -y --setopt=install_weak_deps=False \
      clang \
      cmake \
      diffutils \
      fd-find \
      file \
      fzf \
      gcc \
      gcc-c++ \
      gh \
      libatomic \
      lld \
      lsd \
      lsof \
      make \
      net-tools \
      netcat \
      openssl \
      openssl-devel \
      patch \
      pkgconf-pkg-config \
      procps-ng \
      python-unversioned-command \
      python3 \
      python3-devel \
      python3-pip \
      ripgrep \
      socat \
      sqlite \
      unzip \
      which \
      zip \
 && dnf clean all

# Node.js from nodejs.org, only the node binary: no npm, npx or corepack.
# A major for its newest release, such as "26", or an exact version.
ARG NODE_VERSION=26
RUN case "$(uname -m)" in \
      x86_64) arch=x64 ;; \
      aarch64) arch=arm64 ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && case "$NODE_VERSION" in \
      *.*) release="v${NODE_VERSION#v}" ;; \
      *) release="latest-v${NODE_VERSION#v}.x" ;; \
    esac \
 && tmp="$(mktemp -d)" \
 && cd "$tmp" \
 && curl -fsSLO "https://nodejs.org/dist/$release/SHASUMS256.txt" \
 && archive="$(grep -oE "node-v[0-9.]+-linux-$arch\.tar\.xz$" SHASUMS256.txt)" \
 && curl -fsSLO "https://nodejs.org/dist/$release/$archive" \
 && grep " $archive\$" SHASUMS256.txt | sha256sum -c - \
 && tar -xJf "$archive" --no-same-owner --strip-components=2 -C /usr/local/bin \
      "${archive%.tar.xz}/bin/node" \
 && cd / \
 && rm -rf "$tmp"

# pnpm: binaries live read-only in /usr/local/bin on the default PATH, while all
# writable state (store, cache, global packages and global bins) lives under
# /sandbox/.pnpm, owned by 1000:1000 (writable by sandbox under OpenShell's
# default Landlock policy and by root in GitHub Actions regardless of HOME).
ENV PNPM_HOME=/sandbox/.pnpm
# A version, a major, or a dist-tag such as "latest".
ARG PNPM_VERSION=latest
# During install, global_bin_dir points at /usr/local/sbin (a symlink to
# /usr/local/bin on Fedora 45) so pnpm and pn land there; the installer puts
# pnpx and pnx in $PNPM_HOME/bin and they run the pnpm next to them, so move
# them alongside and drop the duplicate pn.
RUN install -d -o 1000 -g 1000 "$PNPM_HOME" \
 && curl -fsSL https://get.pnpm.io/install.sh \
    | PNPM_VERSION="$PNPM_VERSION" \
      PNPM_NO_MODIFY_PATH=1 \
      pnpm_config_global_bin_dir=/usr/local/sbin \
      sh - \
 && mv "$PNPM_HOME/bin/pnpx" "$PNPM_HOME/bin/pnx" /usr/local/bin/ \
 && rm -rf "$PNPM_HOME/bin" /root/.cache/pnpm \
 && install -d -o 1000 -g 1000 "$PNPM_HOME/bin" "$PNPM_HOME/cache" \
 && chown -R 1000:1000 "$PNPM_HOME"

# After the install step, so changing these doesn't download pnpm again. At
# runtime, global_bin_dir points under /sandbox/.pnpm so `pnpm add -g` doesn't
# need write access to /usr.
ENV pnpm_config_cache_dir=/sandbox/.pnpm/cache \
    pnpm_config_global_bin_dir=/sandbox/.pnpm/bin \
    pnpm_config_fetch_retries=6 \
    pnpm_config_fetch_retry_factor=2 \
    pnpm_config_fetch_retry_mintimeout=3750 \
    pnpm_config_fetch_retry_maxtimeout=120000 \
    pnpm_config_strict_ssl=true \
    pnpm_config_prefer_offline=true \
    pnpm_config_prefer_frozen_lockfile=true \
    pnpm_config_verify_store_integrity=true \
    pnpm_config_update_notifier=false

# Rust, from the official image. Proxies live read-only in /usr/local/bin so
# every command resolves on the default PATH. RUSTUP_HOME lives under /sandbox
# owned by 1000:1000 so sandbox (and root in CI) can add components, targets or
# toolchains under OpenShell's default Landlock policy. CARGO_HOME is unset so
# cargo uses $HOME/.cargo (/sandbox/.cargo in OpenShell, /github/home/.cargo in
# GitHub Actions).
COPY --from=rust --chown=1000:1000 /usr/local/rustup /sandbox/.rustup
COPY --from=rust /usr/local/cargo/bin/ /usr/local/bin/
ENV RUSTUP_HOME=/sandbox/.rustup

# cargo-nextest, the test runner: no upstream image, so its release archive,
# pinned by SHA-256 per architecture. Dependabot can't update it: bump the
# version and both SHA-256 values together, from the release's .sha256 assets.
ARG NEXTEST_VERSION=0.9.152
ARG NEXTEST_SHA256_AMD64=d039b43c3e0958441b6ad0a39c8884d018b3d2e8fb9928f209074b1100b5e17a
ARG NEXTEST_SHA256_ARM64=ca1f81a5b86533eb45ab97e0064aa88e925e53aab9a698ca6331a7cad1f85f07
RUN case "$(uname -m)" in \
      x86_64) target=x86_64-unknown-linux-gnu sha256="$NEXTEST_SHA256_AMD64" ;; \
      aarch64) target=aarch64-unknown-linux-gnu sha256="$NEXTEST_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && archive="cargo-nextest-$NEXTEST_VERSION-$target.tar.gz" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/nextest-rs/nextest/releases/download/cargo-nextest-$NEXTEST_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && tar -xzf "$tmp/$archive" --no-same-owner -C /usr/local/bin cargo-nextest \
 && rm -rf "$tmp"

# Single binaries from the images above, one layer each.
COPY --from=jq /jq /usr/local/bin/jq
COPY --from=yq /usr/bin/yq /usr/local/bin/yq
COPY --from=betterleaks /usr/bin/betterleaks /usr/local/bin/betterleaks
COPY --from=dbmate /usr/local/bin/dbmate /usr/local/bin/dbmate
COPY --from=adrs /usr/local/bin/adrs /usr/local/bin/adrs
COPY --from=shfmt /bin/shfmt /usr/local/bin/shfmt
COPY --from=uv /uv /uvx /usr/local/bin/

# CLI tools without upstream images, each pinned by SHA-256 per architecture.
# Dependabot can't update them: bump the version and both SHA-256 values together.

# Task (go-task/task): Fedora's `task` package is Taskwarrior and `go-task`
# installs as /usr/bin/go-task, so install the upstream release as /usr/local/bin/task.
ARG TASK_VERSION=3.55.0
ARG TASK_SHA256_AMD64=82ed42072d958476ee5da1619366bcc6bff06cc567eb1403e83be3b03a21dd03
ARG TASK_SHA256_ARM64=6dadcfe592c04b1ac4cbb3175cf4388a61e01359ce699164a2ddf441a50d36db
RUN case "$(uname -m)" in \
      x86_64) arch=amd64 sha256="$TASK_SHA256_AMD64" ;; \
      aarch64) arch=arm64 sha256="$TASK_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && archive="task_linux_$arch.tar.gz" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/go-task/task/releases/download/v$TASK_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && tar -xzf "$tmp/$archive" --no-same-owner -C /usr/local/bin task \
 && rm -rf "$tmp"

# ast-grep: unpack only ast-grep, leaving out the deprecated `sg` alias so it
# doesn't shadow /usr/bin/sg.
ARG AST_GREP_VERSION=0.51.3
ARG AST_GREP_SHA256_AMD64=22803eb0c5bf83164fb7fd76d4721d355ecf0c8466ef47342c1ec7d80897ca47
ARG AST_GREP_SHA256_ARM64=5b44fd68e78744934b359b07badce347d4197ed50b341d50f1f99d056ecedb08
RUN case "$(uname -m)" in \
      x86_64) target=x86_64-unknown-linux-gnu sha256="$AST_GREP_SHA256_AMD64" ;; \
      aarch64) target=aarch64-unknown-linux-gnu sha256="$AST_GREP_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && archive="app-$target.zip" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/ast-grep/ast-grep/releases/download/$AST_GREP_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && unzip -q "$tmp/$archive" ast-grep -d "$tmp" \
 && install -m 0755 "$tmp/ast-grep" /usr/local/bin/ast-grep \
 && rm -rf "$tmp"

# hyperfine: upstream 2.x release (Fedora 45 ships 1.20.0).
ARG HYPERFINE_VERSION=2.0.0
ARG HYPERFINE_SHA256_AMD64=ae2beda2ac99c098427e4f755244552daf20e514422889cca6d44421e2d93c87
ARG HYPERFINE_SHA256_ARM64=f8244d1e17f8da23ee6b3ae2cdc04a6a185a450f6b74e09bff12e498038fcbc9
RUN case "$(uname -m)" in \
      x86_64) target=x86_64-unknown-linux-gnu sha256="$HYPERFINE_SHA256_AMD64" ;; \
      aarch64) target=aarch64-unknown-linux-gnu sha256="$HYPERFINE_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && dir="hyperfine-v$HYPERFINE_VERSION-$target" \
 && archive="$dir.tar.gz" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/sharkdp/hyperfine/releases/download/v$HYPERFINE_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && tar -xzf "$tmp/$archive" --no-same-owner --strip-components=1 -C /usr/local/bin "$dir/hyperfine" \
 && rm -rf "$tmp"

# dnslookup: DNS query client.
ARG DNSLOOKUP_VERSION=1.12.0
ARG DNSLOOKUP_SHA256_AMD64=bedcf2a10777cd51d1b07a470e8573c4468497ef765d894bef445e0af61d2f07
ARG DNSLOOKUP_SHA256_ARM64=bba37c4a370d7d21234f430559e4987bc45f0a178d4b8b7c6b1809f763250702
RUN case "$(uname -m)" in \
      x86_64) arch=amd64 sha256="$DNSLOOKUP_SHA256_AMD64" ;; \
      aarch64) arch=arm64 sha256="$DNSLOOKUP_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && archive="dnslookup-linux-$arch-v$DNSLOOKUP_VERSION.tar.gz" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/ameshkov/dnslookup/releases/download/v$DNSLOOKUP_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && tar -xzf "$tmp/$archive" --no-same-owner --strip-components=1 -C /usr/local/bin "linux-$arch/dnslookup" \
 && rm -rf "$tmp"

# trippy (`trip`): network diagnostic / traceroute tool.
ARG TRIPPY_VERSION=0.13.0
ARG TRIPPY_SHA256_AMD64=c4245db59d3251df3c3045752d931afbed00b97896adeb93be62bf0bf3933f09
ARG TRIPPY_SHA256_ARM64=0afa3fc574066ff0d91d9e81ec0da012822c83bb39f691f52b562f9b6bbdaae3
RUN case "$(uname -m)" in \
      x86_64) target=x86_64-unknown-linux-gnu sha256="$TRIPPY_SHA256_AMD64" ;; \
      aarch64) target=aarch64-unknown-linux-gnu sha256="$TRIPPY_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && dir="trippy-$TRIPPY_VERSION-$target" \
 && archive="$dir.tar.gz" \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/$archive" \
      "https://github.com/fujiapple852/trippy/releases/download/$TRIPPY_VERSION/$archive" \
 && echo "$sha256  $tmp/$archive" | sha256sum -c - \
 && tar -xzf "$tmp/$archive" --no-same-owner --strip-components=1 -C /usr/local/bin "$dir/trip" \
 && rm -rf "$tmp"

# GitHub CLI extensions: binaries live read-only in /usr/local/bin and are
# registered as pinned extensions under $XDG_DATA_HOME/gh/extensions so
# `gh actions-lock` and `gh stack` work in both OpenShell (HOME=/sandbox) and
# GitHub Actions (HOME=/github/home). No upstream images, so each release binary
# is pinned by SHA-256 per architecture (from the GitHub release's asset digest).
ENV XDG_DATA_HOME=/sandbox/.local/share

ARG GH_ACTIONS_LOCK_VERSION=0.5.1
ARG GH_ACTIONS_LOCK_SHA256_AMD64=94009f287cfcc046ff371824824c203a8a44c981ca2dac344052744897c29c3a
ARG GH_ACTIONS_LOCK_SHA256_ARM64=b51f0ba96784950bf945272c7e0d3f9fb4c53d378b37070f8eb6cdbe71b190a8
RUN case "$(uname -m)" in \
      x86_64) arch=amd64 sha256="$GH_ACTIONS_LOCK_SHA256_AMD64" ;; \
      aarch64) arch=arm64 sha256="$GH_ACTIONS_LOCK_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/gh-actions-lock" \
      "https://github.com/github/gh-actions-lock/releases/download/v$GH_ACTIONS_LOCK_VERSION/linux-$arch" \
 && echo "$sha256  $tmp/gh-actions-lock" | sha256sum -c - \
 && install -m 0755 "$tmp/gh-actions-lock" /usr/local/bin/gh-actions-lock \
 && rm -rf "$tmp" \
 && dir="$XDG_DATA_HOME/gh/extensions/gh-actions-lock" \
 && install -d -o 1000 -g 1000 /sandbox/.local "$XDG_DATA_HOME" "$XDG_DATA_HOME/gh" "$XDG_DATA_HOME/gh/extensions" "$dir" \
 && ln -s /usr/local/bin/gh-actions-lock "$dir/gh-actions-lock" \
 && printf 'owner: github\nname: gh-actions-lock\nhost: github.com\ntag: v%s\nispinned: true\npath: %s/gh-actions-lock\n' \
      "$GH_ACTIONS_LOCK_VERSION" "$dir" > "$dir/manifest.yml" \
 && chown -hR 1000:1000 "$dir"

ARG GH_STACK_VERSION=0.3.0
ARG GH_STACK_SHA256_AMD64=957e822cfa7e435cd84a297cd96c419b58e51e3ac58be249762c24bd9e45099b
ARG GH_STACK_SHA256_ARM64=803ec91eeba9b2ac38827e299a79830fe75ca7284f0c28d60e6a2704bb34ed13
RUN case "$(uname -m)" in \
      x86_64) arch=amd64 sha256="$GH_STACK_SHA256_AMD64" ;; \
      aarch64) arch=arm64 sha256="$GH_STACK_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac \
 && tmp="$(mktemp -d)" \
 && curl -fsSL -o "$tmp/gh-stack" \
      "https://github.com/github/gh-stack/releases/download/v$GH_STACK_VERSION/linux-$arch" \
 && echo "$sha256  $tmp/gh-stack" | sha256sum -c - \
 && install -m 0755 "$tmp/gh-stack" /usr/local/bin/gh-stack \
 && rm -rf "$tmp" \
 && dir="$XDG_DATA_HOME/gh/extensions/gh-stack" \
 && install -d -o 1000 -g 1000 /sandbox/.local "$XDG_DATA_HOME" "$XDG_DATA_HOME/gh" "$XDG_DATA_HOME/gh/extensions" "$dir" \
 && ln -s /usr/local/bin/gh-stack "$dir/gh-stack" \
 && printf 'owner: github\nname: gh-stack\nhost: github.com\ntag: v%s\nispinned: true\npath: %s/gh-stack\n' \
      "$GH_STACK_VERSION" "$dir" > "$dir/manifest.yml" \
 && chown -hR 1000:1000 "$dir"

# Agent CLIs from the agents stage, placed last so updating an agent doesn't
# invalidate the toolchain layers above. Symlinks target the launchers rather
# than a specific release so self-updates by sandbox are picked up here too.
COPY --from=agents --chown=1000:1000 /sandbox/ /sandbox/
RUN ln -s /sandbox/.local/bin/claude /usr/local/bin/claude \
 && ln -s /sandbox/.local/bin/codex /usr/local/bin/codex \
 && ln -s /sandbox/.local/bin/agy /usr/local/bin/agy

ENV PATH=/sandbox/.cargo/bin:/sandbox/.pnpm/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
WORKDIR /sandbox
CMD ["/bin/bash"]

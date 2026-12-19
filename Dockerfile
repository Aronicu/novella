FROM alpine:3.25 AS builder

RUN apk add --no-cache \
    bash \
    binutils \
    clang22 \
    g++ \
    git \
    git-lfs \
    libxml2-dev \
    linux-headers \
    lld22 \
    llvm22-dev \
    make \
    musl-dev \
    zlib-dev \
    zstd-dev

ENV PATH="/usr/lib/llvm22/bin:${PATH}"
ENV LLVM_CONFIG="/usr/lib/llvm22/bin/llvm-config"

RUN git clone --depth=1 --branch master https://github.com/odin-lang/Odin.git /opt/odin \
    && cd /opt/odin \
    && ./build_odin.sh release

ARG NOVELLA_REF=""

RUN git lfs install --skip-repo \
    && if [ -n "$NOVELLA_REF" ]; then \
        git clone --depth=1 --branch "$NOVELLA_REF" https://github.com/Aronicu/novella.git /src/novella; \
    else \
        git clone --depth=1 https://github.com/Aronicu/novella.git /src/novella; \
    fi \
    && git -C /src/novella lfs pull

WORKDIR /src/novella

RUN cd sqlite3 && sh ./build.sh \
    && cd /src/novella \
    && NOVELLA_VERSION="$(git describe --tags --exact-match --match 'release*' 2>/dev/null || true)" \
    && if [ -z "$NOVELLA_VERSION" ]; then \
        NOVELLA_VERSION="dev-$(git log -1 --format=%cd --date=format:%Y-%m)-$(git rev-parse --short HEAD)"; \
    fi \
    && /opt/odin/odin build . -out:/src/novella/novella -o:speed -define:NOVELLA_VERSION="$NOVELLA_VERSION" \
    && strip /src/novella/novella

FROM alpine:3.25

WORKDIR /app

COPY --from=builder /src/novella/novella /app/novella

RUN mkdir -p /app/library /app/static/covers \
    && ln -sf /dev/stdout /app/novella.log \
    && printf '%s\n' \
        '#!/bin/sh' \
        'set -e' \
        'PORT="${PORT:-3000}"' \
        'printf "{\"port\":%s,\"bind_address\":\"0.0.0.0\",\"library_dir\":\"library\"}\n" "$PORT" > /app/novella.json' \
        'exec /app/novella --server' \
        > /usr/local/bin/entrypoint.sh \
    && chmod +x /usr/local/bin/entrypoint.sh

ENV PORT=3000

EXPOSE 3000

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

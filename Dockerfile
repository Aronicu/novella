FROM alpine:3.25 AS builder

RUN apk add --no-cache \
    bash \
    binutils \
    clang22 \
    g++ \
    git \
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

ARG ODIN_REF=master

RUN git init /opt/odin \
    && git -C /opt/odin remote add origin https://github.com/odin-lang/Odin.git \
    && git -C /opt/odin fetch --depth=1 origin "$ODIN_REF" \
    && git -C /opt/odin checkout FETCH_HEAD \
    && cd /opt/odin \
    && ./build_odin.sh release

WORKDIR /src/novella

COPY sqlite3/build.sh sqlite3/build.sh
COPY sqlite3/src sqlite3/src
RUN sed -i 's/\r$//' sqlite3/build.sh && sh sqlite3/build.sh

COPY . .

ARG NOVELLA_VERSION=dev

RUN /opt/odin/odin build src -out:/src/novella/novella -o:speed -define:NOVELLA_VERSION="$NOVELLA_VERSION" \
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

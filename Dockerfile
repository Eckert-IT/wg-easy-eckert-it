
# ==================================================
# WG-EASY - ECKERT-IT SECURITY BUILD
#
# Massnahme A:
# Remove npm and npx from the runtime image.
#
# Massnahme B:
# Update vulnerable AmneziaWG-Go dependencies.
#
# Additional security tools:
# govulncheck (build stage only).
# ==================================================


# ==================================================
# STAGE 1 - BUILD WEB UI
# ==================================================

FROM docker.io/library/node:lithium-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb AS build

WORKDIR /app

# Update Corepack.
RUN npm install --global corepack@latest

# Install pnpm.
RUN corepack enable pnpm

# Copy Web UI dependencies.
COPY src/package.json src/pnpm-lock.yaml src/pnpm-workspace.yaml ./

RUN pnpm install

# Build Web UI.
COPY src ./

RUN pnpm build


# ==================================================
# AMNEZIAWG - UPSTREAM VERSIONS
# ==================================================

# renovate: datasource=github-releases depName=amnezia-vpn/amneziawg-tools
ARG AWGTOOLS_BRANCH=v3.1.20260812

# renovate: datasource=github-tags depName=amnezia-vpn/amneziawg-go
ARG AWGGO_BRANCH=v3.1.20261116


# ==================================================
# ECKERT-IT - GO DEPENDENCY VERSIONS
# ==================================================

ARG GO_CRYPTO_VERSION=v0.59.0
ARG GO_NET_VERSION=v0.63.0
ARG GO_SYS_VERSION=v0.50.0

ARG GOVULNCHECK_VERSION=v1.10.0

ENV GOTOOLCHAIN=auto


# ==================================================
# INSTALL BUILD DEPENDENCIES
# ==================================================

RUN apk add --no-cache \
    linux-headers \
    build-base \
    go \
    git

RUN go version


# ==================================================
# DOWNLOAD ORIGINAL AMNEZIAWG SOURCE CODE
# ==================================================

RUN git clone \
      --depth 1 \
      --branch "${AWGTOOLS_BRANCH}" \
      https://github.com/amnezia-vpn/amneziawg-tools.git \
    && git clone \
      --depth 1 \
      --branch "${AWGGO_BRANCH}" \
      https://github.com/amnezia-vpn/amneziawg-go.git


# ==================================================
# ECKERT-IT - UPDATE GO DEPENDENCIES
# ==================================================

RUN set -eux; \
    cd /app/amneziawg-go; \
    echo "=== ORIGINAL GO DEPENDENCIES ==="; \
    cat go.mod; \
    echo "=== UPDATE GO DEPENDENCIES ==="; \
    go get \
      "golang.org/x/crypto@${GO_CRYPTO_VERSION}" \
      "golang.org/x/net@${GO_NET_VERSION}" \
      "golang.org/x/sys@${GO_SYS_VERSION}"; \
    go mod tidy; \
    go mod verify; \
    echo "=== VERIFY GO DEPENDENCY VERSIONS ==="; \
    test "$(go list -m -f '{{.Version}}' golang.org/x/crypto)" = "${GO_CRYPTO_VERSION}"; \
    test "$(go list -m -f '{{.Version}}' golang.org/x/net)" = "${GO_NET_VERSION}"; \
    test "$(go list -m -f '{{.Version}}' golang.org/x/sys)" = "${GO_SYS_VERSION}"; \
    echo "=== UPDATED GO DEPENDENCIES ==="; \
    cat go.mod; \
    go version; \
    go list -m all


# ==================================================
# BUILD AMNEZIAWG-GO
# ==================================================

RUN set -eux; \
    cd /app/amneziawg-go; \
    make; \
    test -s ./amneziawg-go; \
    go version -m ./amneziawg-go; \
    sha256sum ./amneziawg-go


# ==================================================
# INSTALL GOVULNCHECK - BUILD STAGE ONLY
# ==================================================

RUN set -eux; \
    cd /app/amneziawg-go; \
    GOBIN=/usr/local/bin \
      go install \
      "golang.org/x/vuln/cmd/govulncheck@${GOVULNCHECK_VERSION}"; \
    test -x /usr/local/bin/govulncheck; \
    go version -m /usr/local/bin/govulncheck


# ==================================================
# BUILD AMNEZIAWG-TOOLS
# ==================================================

RUN cd /app/amneziawg-tools/src && \
    make && \
    sed -i 's|\[\[ $proto == -4 \]\] && cmd sysctl -q net\.ipv4\.conf\.all\.src_valid_mark=1|[[ $proto == -4 ]] \&\& [[ $(sysctl -n net.ipv4.conf.all.src_valid_mark) != 1 ]] \&\& cmd sysctl -q net.ipv4.conf.all.src_valid_mark=1|' ./wg-quick/linux.bash


# ==================================================
# STAGE 2 - BUILD LIBSQL
# ==================================================

FROM docker.io/library/node:lithium-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb AS build-libsql

WORKDIR /app

RUN npm install --no-save --omit=dev libsql


# ==================================================
# STAGE 3 - FINAL RUNTIME IMAGE
# ==================================================

FROM docker.io/library/node:lithium-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb

WORKDIR /app


# ==================================================
# HEALTHCHECK
# ==================================================

HEALTHCHECK --interval=1m --timeout=5s --retries=3 CMD /usr/bin/wg show "${WG_INTERFACE:-wg0}" public-key >/dev/null 2>&1 || /usr/bin/awg show "${WG_INTERFACE:-wg0}" public-key >/dev/null


# ==================================================
# COPY WEB APPLICATION
# ==================================================

COPY --from=build /app/.output /app

COPY --from=build /app/server/database/migrations /app/server/database/migrations


# ==================================================
# COPY LIBSQL
# ==================================================

COPY --from=build-libsql /app/node_modules /app/server/node_modules


# ==================================================
# COPY ADMINISTRATIVE CLI
# ==================================================

COPY --from=build /app/cli/cli.sh /usr/local/bin/cli

RUN chmod +x /usr/local/bin/cli


# ==================================================
# COPY PATCHED AMNEZIAWG-GO
# ==================================================

COPY --from=build /app/amneziawg-go/amneziawg-go /usr/bin/amneziawg-go

RUN chmod +x /usr/bin/amneziawg-go


# ==================================================
# COPY AMNEZIAWG-TOOLS
# ==================================================

COPY --from=build /app/amneziawg-tools/src/wg /usr/bin/awg

COPY --from=build /app/amneziawg-tools/src/wg-quick/linux.bash /usr/bin/awg-quick

RUN chmod +x \
    /usr/bin/awg \
    /usr/bin/awg-quick


# ==================================================
# INSTALL RUNTIME PACKAGES
# ==================================================

RUN apk add --no-cache \
    dpkg \
    dumb-init \
    iptables \
    ip6tables \
    nftables \
    kmod \
    iptables-legacy \
    wireguard-go \
    wireguard-tools


# ==================================================
# AMNEZIAWG CONFIGURATION
# ==================================================

RUN mkdir -p /etc/amnezia

RUN ln -s /etc/wireguard /etc/amnezia/amneziawg


# ==================================================
# IPTABLES LEGACY
# ==================================================

RUN update-alternatives \
    --install /usr/sbin/iptables iptables /usr/sbin/iptables-legacy 10 \
    --slave /usr/sbin/iptables-restore iptables-restore /usr/sbin/iptables-legacy-restore \
    --slave /usr/sbin/iptables-save iptables-save /usr/sbin/iptables-legacy-save

RUN update-alternatives \
    --install /usr/sbin/ip6tables ip6tables /usr/sbin/ip6tables-legacy 10 \
    --slave /usr/sbin/ip6tables-restore ip6tables-restore /usr/sbin/ip6tables-legacy-restore \
    --slave /usr/sbin/ip6tables-save ip6tables-save /usr/sbin/ip6tables-legacy-save


# ==================================================
# IPTABLES NFT FALLBACK
# ==================================================

RUN update-alternatives \
    --install /usr/sbin/iptables iptables /usr/sbin/iptables-nft 5 \
    --slave /usr/sbin/iptables-restore iptables-restore /usr/sbin/iptables-nft-restore \
    --slave /usr/sbin/iptables-save iptables-save /usr/sbin/iptables-nft-save

RUN update-alternatives \
    --install /usr/sbin/ip6tables ip6tables /usr/sbin/ip6tables-nft 5 \
    --slave /usr/sbin/ip6tables-restore ip6tables-restore /usr/sbin/ip6tables-nft-restore \
    --slave /usr/sbin/ip6tables-save ip6tables-save /usr/sbin/ip6tables-nft-save


# ==================================================
# IPTABLES BACKEND SELECTION
# ==================================================

COPY docker/iptables-backend.sh /usr/local/bin/iptables-backend

RUN chmod +x /usr/local/bin/iptables-backend


# ==================================================
# ENVIRONMENT
# ==================================================

ENV DEBUG=Server,WireGuard,Database,CMD,Firewall
ENV PORT=51821
ENV HOST=0.0.0.0
ENV INSECURE=false
ENV INIT_ENABLED=false
ENV DISABLE_IPV6=false


# ==================================================
# IMAGE METADATA
# ==================================================

LABEL org.opencontainers.image.source=https://github.com/Eckert-IT/wg-easy-eckert-it

LABEL org.opencontainers.image.description="wg-easy with Eckert-IT runtime and Go dependency security hardening"


# ==================================================
# ECKERT-IT - RUNTIME SECURITY HARDENING
#
# Remove npm and npx.
# Do not remove Node.js or application dependencies.
# ==================================================

RUN set -eux; \
    test -d /usr/local/lib/node_modules/npm; \
    rm -rf /usr/local/lib/node_modules/npm; \
    rm -f /usr/local/bin/npm /usr/local/bin/npx; \
    test ! -e /usr/local/lib/node_modules/npm; \
    test ! -L /usr/local/bin/npm; \
    test ! -L /usr/local/bin/npx; \
    ! command -v npm; \
    ! command -v npx; \
    ! command -v go; \
    ! command -v govulncheck; \
    node --version


# ==================================================
# START WEB UI
# ==================================================

CMD ["/usr/bin/dumb-init", "iptables-backend", "node", "server/index.mjs"]
